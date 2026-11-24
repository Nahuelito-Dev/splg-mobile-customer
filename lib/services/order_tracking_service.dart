import 'dart:async';
import 'dart:developer';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:splg_customer/core/config/app_config.dart';
import 'package:splg_customer/core/network/api_client.dart';
import 'package:splg_customer/core/network/order_gone.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import 'package:splg_lib/network/api_error_text.dart';

/// Código de entrega del pedido (`GET /api/v3/orders/:id/delivery-code`): lo
/// ve el cliente y se lo dice al chofer cuando llega. El chofer es quien lo
/// escribe; el cliente nunca confirma la entrega por su cuenta.
class DeliveryCodeInfo {
  const DeliveryCodeInfo({
    required this.code,
    this.attempts = 0,
    this.blocked = false,
  });

  /// Los 6 dígitos tal como los manda el back.
  final String code;

  /// Intentos fallidos del chofer con este código.
  final int attempts;

  /// El chofer agotó los intentos: hay que generar un código nuevo.
  final bool blocked;
}

/// Cómo terminó pedir o regenerar el código de entrega.
/// - `notAvailable`: 409 `ORDER_WITHOUT_DELIVERY_CODE` (el pedido no está
///   aceptado ni en camino) o 404: no hay código que mostrar.
/// - `sessionExpired`: 401.
/// - `networkError`: sin respuesta (sin conexión, timeout).
/// - `failed`: cualquier otro rechazo (403, 5xx...).
enum DeliveryCodeResult {
  success,
  notAvailable,
  sessionExpired,
  networkError,
  failed,
}

class DeliveryCodeOutcome {
  const DeliveryCodeOutcome(this.result, {this.info, this.message});

  final DeliveryCodeResult result;
  final DeliveryCodeInfo? info;

  /// Texto listo para mostrar cuando no es éxito.
  final String? message;

  bool get isSuccess => result == DeliveryCodeResult.success;
}

/// Aviso `order:delivery-code-failed`: el chofer ingresó un código incorrecto.
class DeliveryCodeFailure {
  const DeliveryCodeFailure({required this.attempts, this.remaining});

  final int attempts;

  /// Intentos que le quedan al chofer (null si el back no lo informó).
  final int? remaining;
}

/// Qué pasó con el pedido sin ser un cambio de estado.
enum OrderLiveEventKind { paymentApproved, paymentRefunded, updated }

/// Aviso en vivo del back (`order:payment-approved`, `order:payment-refunded`,
/// `order:updated`). Lleva lo justo para armar el texto; el pedido se relee.
class OrderLiveEvent {
  const OrderLiveEvent(
    this.kind, {
    this.isDeposit = false,
    this.amount,
    this.totalAmount,
    this.previousTotalAmount,
  });

  final OrderLiveEventKind kind;

  /// `payment-approved` de la seña de una reserva (`tipo: 'deposit'`).
  final bool isDeposit;

  /// Importe devuelto (`payment-refunded`).
  final double? amount;

  /// Total nuevo y anterior (`updated`).
  final double? totalAmount;
  final double? previousTotalAmount;
}

class DriverLocationUpdate {
  const DriverLocationUpdate({
    required this.lat,
    required this.lng,
    required this.heading,
    this.at,
  });

  final double lat;
  final double lng;
  final double heading;

  /// Hora de la posición según el servidor (`at` de `order:driver-location`).
  final DateTime? at;
}

/// Chofer asignado tal como lo manda el back en `order:accepted` y
/// `order:on-the-way`. `photoUrl` es una URL firmada que vence en minutos.
class DriverInfo {
  const DriverInfo({this.name, this.phone, this.photoUrl});

  final String? name;
  final String? phone;
  final String? photoUrl;
}

/// Resultado de `GET /orders/:id/driver-photo?modo=url`.
/// [url] nulo: el chofer no tiene foto o el back no la da (409/404).
/// [failed]: no se pudo consultar (red, 5xx); no dice nada sobre la foto.
class DriverPhotoLookup {
  const DriverPhotoLookup({this.url, this.expiresAt, this.failed = false});

  final String? url;
  final DateTime? expiresAt;
  final bool failed;
}

class OrderTrackingService {
  final _apiClient = ApiClient();
  io.Socket? _socket;

  /// Pedido que estamos siguiendo: filtramos los eventos que llegan al room del
  /// cliente para reaccionar solo a ESTE pedido.
  String? _trackedOrderId;

  final _driverLocationController =
      StreamController<DriverLocationUpdate>.broadcast();
  final _orderStatusController = StreamController<String>.broadcast();
  final _driverController = StreamController<DriverInfo>.broadcast();
  final _cancellationController = StreamController<String>.broadcast();
  final _cancelledByController = StreamController<String>.broadcast();
  final _arrivedController = StreamController<void>.broadcast();
  final _codeFailedController =
      StreamController<DeliveryCodeFailure>.broadcast();
  final _codeBlockedController = StreamController<void>.broadcast();
  final _expressDegradedController = StreamController<void>.broadcast();
  final _orderChangedController = StreamController<void>.broadcast();
  final _revisitController = StreamController<void>.broadcast();
  final _liveEventController = StreamController<OrderLiveEvent>.broadcast();

  /// Si el back cortó la conexión por el token vencido (`server:session-expired`):
  /// socket.io no reconecta solo cuando corta el servidor.
  bool _reconnectOnServerCut = false;

  Stream<DriverLocationUpdate> get driverLocationUpdates =>
      _driverLocationController.stream;
  Stream<String> get orderStatusUpdates => _orderStatusController.stream;
  Stream<DriverInfo> get driverUpdates => _driverController.stream;

  /// Motivo de una cancelación (`reason` de `order:cancelled`); sale antes que
  /// el cambio de estado.
  Stream<String> get cancellationReasons => _cancellationController.stream;

  /// Quién canceló (`cancelledBy` de `order:cancelled`: customer, admin,
  /// driver o system).
  Stream<String> get cancelledBys => _cancelledByController.stream;

  /// El repartidor avisó que llegó (`order:arrived`).
  Stream<void> get arrivedUpdates => _arrivedController.stream;

  /// El chofer ingresó un código incorrecto (`order:delivery-code-failed`).
  Stream<DeliveryCodeFailure> get deliveryCodeFailures =>
      _codeFailedController.stream;

  /// El chofer agotó los intentos (`order:delivery-code-blocked`): el cliente
  /// tiene que generar un código nuevo.
  Stream<void> get deliveryCodeBlocks => _codeBlockedController.stream;

  /// Un pedido express pasó al reparto común (`order:express-degraded`).
  Stream<void> get expressDegradedUpdates => _expressDegradedController.stream;

  /// El pedido cambió sin cambiar de estado: lo modificó el cliente
  /// (`order:updated`), se aprobó el pago (`order:payment-approved`) o se
  /// reintegró (`order:payment-refunded`). Hay que volver a leerlo.
  Stream<void> get orderChanges => _orderChangedController.stream;

  /// No se pudo entregar y hay una nueva visita, o la nueva visita cambió
  /// (`order:rescheduled`, `order:delivery-failed`). Hay que volver a leerla.
  Stream<void> get revisitChanges => _revisitController.stream;

  /// El mismo aviso que [orderChanges], con lo necesario para contárselo al
  /// cliente. Llega después de pedir la relectura.
  Stream<OrderLiveEvent> get liveEvents => _liveEventController.stream;

  /// Renueva la URL firmada de la foto del chofer. 409 (pedido fuera de
  /// aceptado/en camino) y 404 no son error: significan "sin foto".
  Future<DriverPhotoLookup> fetchDriverPhoto(
    String orderId,
    String token,
  ) async {
    try {
      final response = await _apiClient.get(
        'orders/$orderId/driver-photo?modo=url',
        token,
      );
      final data = _toMap(response.data);
      final url = data?['url']?.toString();
      if (data == null || url == null || url.isEmpty) {
        return const DriverPhotoLookup();
      }
      return DriverPhotoLookup(
        url: url,
        expiresAt: DateTime.tryParse(data['expiresAt']?.toString() ?? ''),
      );
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 409 || code == 404) {
        return const DriverPhotoLookup();
      }
      log('e in fetchDriverPhoto: ${e.type}');
      return const DriverPhotoLookup(failed: true);
    } catch (e) {
      log('e in fetchDriverPhoto: ${e.runtimeType}');
      return const DriverPhotoLookup(failed: true);
    }
  }

  /// `GET /orders/:id`. Null ante red o 5xx (se puede reintentar); lanza
  /// [orderGoneFailure] ante 404/410: el pedido ya no existe para este usuario
  /// y volver a pedirlo no cambia nada.
  Future<Map<String, dynamic>?> fetchOrderById(
    String orderId,
    String token,
  ) async {
    try {
      final response = await _apiClient.get('orders/$orderId', token);
      if (response.statusCode != 200) {
        return null;
      }

      final data = _toMap(response.data);
      if (data == null) {
        return null;
      }

      return _extractOrderMap(data) ?? data;
    } catch (e) {
      if (isOrderGone(e)) throw orderGoneFailure;
      log('e in fetchOrderById: ${e.toString()}');
      return null;
    }
  }

  /// `GET /api/v3/orders/:id/delivery-code`: el código de 6 dígitos del pedido.
  Future<DeliveryCodeOutcome> fetchDeliveryCode(
    String orderId,
    String token,
  ) =>
      _deliveryCodeRequest(
        () => _apiClient.get(_deliveryCodePath(orderId), token),
      );

  /// `POST /api/v3/orders/:id/delivery-code/regenerate`: código nuevo (sólo con
  /// el pedido en camino); los intentos del chofer vuelven a cero.
  Future<DeliveryCodeOutcome> regenerateDeliveryCode(
    String orderId,
    String token,
  ) =>
      _deliveryCodeRequest(
        () => _apiClient.post(
          '${_deliveryCodePath(orderId)}/regenerate',
          const <String, dynamic>{},
          token,
        ),
      );

  String _deliveryCodePath(String orderId) =>
      '${AppConfig.apiV3Url}orders/$orderId/delivery-code';

  Future<DeliveryCodeOutcome> _deliveryCodeRequest(
    Future<Response> Function() send,
  ) async {
    try {
      final response = await send();
      final status = response.statusCode ?? 0;
      final data = _toMap(response.data);
      if (status >= 200 && status < 300) {
        final code = data?['deliveryCode']?.toString().trim();
        if (data == null || code == null || code.isEmpty) {
          return const DeliveryCodeOutcome(
            DeliveryCodeResult.failed,
            message: ApiErrorText.generic,
          );
        }
        return DeliveryCodeOutcome(
          DeliveryCodeResult.success,
          info: DeliveryCodeInfo(
            code: code,
            attempts: _toInt(data['attempts']) ?? 0,
            blocked: data['blocked'] == true,
          ),
        );
      }
      return _deliveryCodeRejection(status, response.data);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      log('e in deliveryCode: ${e.type} $status');
      if (status == null) {
        return const DeliveryCodeOutcome(
          DeliveryCodeResult.networkError,
          message: ApiErrorText.offline,
        );
      }
      return _deliveryCodeRejection(status, e.response?.data);
    } catch (e) {
      log('e in deliveryCode: ${e.runtimeType}');
      return const DeliveryCodeOutcome(
        DeliveryCodeResult.failed,
        message: ApiErrorText.generic,
      );
    }
  }

  DeliveryCodeOutcome _deliveryCodeRejection(int status, dynamic data) {
    if (status == 401) {
      return DeliveryCodeOutcome(
        DeliveryCodeResult.sessionExpired,
        message: ApiErrorText.of(status, data),
      );
    }
    if (status == 404 ||
        (status == 409 &&
            data is Map &&
            data['code'] == 'ORDER_WITHOUT_DELIVERY_CODE')) {
      return const DeliveryCodeOutcome(
        DeliveryCodeResult.notAvailable,
        message: notAvailableText,
      );
    }
    return DeliveryCodeOutcome(
      DeliveryCodeResult.failed,
      message: ApiErrorText.of(status, data),
    );
  }

  static const notAvailableText =
      'Tu código de entrega se muestra cuando el pedido está aceptado o en camino.';

  /// Auth del handshake de Socket.IO: una función que pide el token en cada
  /// conexión (también en las reconexiones). El token de Firebase vence en una
  /// hora; uno tomado una sola vez al abrir el seguimiento deja de valer y el
  /// back rechaza la reconexión.
  static void Function(void Function(Map<String, dynamic>) done) authFor(
    Future<String?> Function() tokenProvider,
  ) {
    return (done) async {
      String? token;
      try {
        token = await tokenProvider();
      } catch (e) {
        log('socket order tracking: no se pudo leer el token: ${e.runtimeType}');
      }
      done(token == null || token.isEmpty
          ? <String, dynamic>{}
          : {'token': token});
    };
  }

  void subscribeToOrder({
    required String orderId,
    required String customerId,
    Future<String?> Function()? tokenProvider,
  }) {
    disconnect();
    _trackedOrderId = orderId;

    final builder = io.OptionBuilder()
        .setTransports(['websocket'])
        .disableAutoConnect()
        .enableReconnection()
        // Sin tope de intentos: el seguimiento dura lo que dura la entrega.
        .setReconnectionDelay(1000)
        .setReconnectionDelayMax(10000);

    _socket = io.io(AppConfig.customersNamespace, builder.build());

    // El CustomersGateway valida el token de Firebase en el handshake
    // (`auth.token`); se pide fresco en cada conexión.
    if (tokenProvider != null) {
      _socket?.auth = authFor(tokenProvider);
    }

    _socket?.onConnect((_) {
      // Nos unimos a nuestra sala de cliente: el backend emite ahí los eventos
      // de NUESTROS pedidos (ubicación del chofer + cambios de estado).
      _socket?.emit('customer:join', {'customerId': customerId});
    });

    // Ubicación del chofer en vivo (mientras el pedido está en camino).
    _socket?.on('order:driver-location', onDriverLocationUpdate);

    // Cambios de estado del pedido → alertas al cliente.
    _socket?.on('order:accepted', onOrderStatusUpdate);
    _socket?.on('order:on-the-way', onOrderStatusUpdate);
    _socket?.on('order:delivered', onOrderStatusUpdate);
    _socket?.on('order:cancelled', onOrderStatusUpdate);
    // El chofer liberó el pedido: vuelve a buscarse repartidor (`pending`).
    _socket?.on('order:searching-driver', onOrderStatusUpdate);
    _socket?.on('order:arrived', onArrived);
    _socket?.on('order:delivery-code-failed', onDeliveryCodeFailed);
    _socket?.on('order:delivery-code-blocked', onDeliveryCodeBlocked);
    _socket?.on('order:express-degraded', onExpressDegraded);
    _socket?.on('order:updated', onOrderUpdated);
    _socket?.on('order:rescheduled', onRevisitChanged);
    _socket?.on('order:delivery-failed', onRevisitChanged);
    _socket?.on('order:payment-approved', onPaymentApproved);
    _socket?.on('order:payment-refunded', onPaymentRefunded);
    _socket?.on('server:session-expired', onSessionExpired);
    _socket?.on('server:access-revoked', onAccessRevoked);

    _socket?.onConnectError((e) => log('socket order tracking connect error'));
    _socket?.onError((e) => log('socket order tracking error: $e'));
    _socket?.onDisconnect((reason) {
      log('socket order tracking disconnected ($reason)');
      // Vuelve con un token nuevo: `auth` lo pide en cada conexión.
      if (takeReconnectAfterDisconnect(reason)) _socket?.connect();
    });

    _socket?.connect();
  }

  void disconnect() {
    _socket?.off('order:driver-location');
    _socket?.off('order:accepted');
    _socket?.off('order:on-the-way');
    _socket?.off('order:delivered');
    _socket?.off('order:cancelled');
    _socket?.off('order:searching-driver');
    _socket?.off('order:arrived');
    _socket?.off('order:delivery-code-failed');
    _socket?.off('order:delivery-code-blocked');
    _socket?.off('order:express-degraded');
    _socket?.off('order:updated');
    _socket?.off('order:rescheduled');
    _socket?.off('order:delivery-failed');
    _socket?.off('order:payment-approved');
    _socket?.off('order:payment-refunded');
    _socket?.off('server:session-expired');
    _socket?.off('server:access-revoked');
    _reconnectOnServerCut = false;
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
    _trackedOrderId = null;
  }

  @visibleForTesting
  void onDriverLocationUpdate(dynamic payload) {
    final data = _toMap(payload);
    if (data == null) {
      return;
    }

    // Ignorar ubicaciones de otros pedidos del mismo cliente.
    if (!_isForTrackedOrder(data)) {
      return;
    }

    final lat = _toDouble(data['lat']);
    final lng = _toDouble(data['lng']);
    if (lat == null || lng == null) {
      return;
    }

    final heading = _toDouble(data['heading']) ?? 0;
    _driverLocationController.add(
      DriverLocationUpdate(
        lat: lat,
        lng: lng,
        heading: heading,
        at: DateTime.tryParse(data['at']?.toString() ?? ''),
      ),
    );
  }

  @visibleForTesting
  void onExpressDegraded(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    _expressDegradedController.add(null);
  }

  @visibleForTesting
  void onOrderChanged(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    _orderChangedController.add(null);
  }

  /// Entrega fallida o nueva visita del pedido en seguimiento: se relee el
  /// pedido (cambió el día de entrega) y su nueva visita.
  @visibleForTesting
  void onRevisitChanged(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    onOrderChanged(payload);
    _revisitController.add(null);
  }

  @visibleForTesting
  void onPaymentApproved(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    onOrderChanged(payload);
    _liveEventController.add(OrderLiveEvent(
      OrderLiveEventKind.paymentApproved,
      isDeposit: data['tipo'] == 'deposit',
    ));
  }

  @visibleForTesting
  void onPaymentRefunded(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    onOrderChanged(payload);
    _liveEventController.add(OrderLiveEvent(
      OrderLiveEventKind.paymentRefunded,
      amount: _toDouble(data['amount']),
    ));
  }

  @visibleForTesting
  void onOrderUpdated(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    onOrderChanged(payload);
    _liveEventController.add(OrderLiveEvent(
      OrderLiveEventKind.updated,
      totalAmount: _toDouble(data['totalAmount']),
      previousTotalAmount: _toDouble(data['previousTotalAmount']),
    ));
  }

  @visibleForTesting
  void onSessionExpired(dynamic _) => _reconnectOnServerCut = true;

  /// Bloqueo o baja de la cuenta: no se vuelve a conectar.
  @visibleForTesting
  void onAccessRevoked(dynamic _) => _reconnectOnServerCut = false;

  /// Si hay que reconectar a mano tras este corte. Sólo una vez por aviso: un
  /// handshake rechazado después no reintenta en bucle.
  @visibleForTesting
  bool takeReconnectAfterDisconnect(dynamic reason) {
    final again = reason == 'io server disconnect' && _reconnectOnServerCut;
    _reconnectOnServerCut = false;
    return again;
  }

  @visibleForTesting
  void onArrived(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    _arrivedController.add(null);
  }

  @visibleForTesting
  void onDeliveryCodeFailed(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    _codeFailedController.add(DeliveryCodeFailure(
      attempts: _toInt(data['attempts']) ?? 0,
      remaining: _toInt(data['remaining']),
    ));
  }

  @visibleForTesting
  void onDeliveryCodeBlocked(dynamic payload) {
    final data = _toMap(payload);
    if (data == null || !_isForTrackedOrder(data)) return;
    _codeBlockedController.add(null);
  }

  @visibleForTesting
  void onOrderStatusUpdate(dynamic payload) {
    final data = _toMap(payload);
    if (data == null) {
      return;
    }

    if (!_isForTrackedOrder(data)) {
      return;
    }

    final driver = _toMap(data['driver']);
    if (driver != null) {
      String? text(dynamic v) {
        final t = v?.toString().trim();
        return (t == null || t.isEmpty) ? null : t;
      }

      _driverController.add(DriverInfo(
        name: text(driver['name']),
        phone: text(driver['phone']),
        photoUrl: text(driver['photoUrl']),
      ));
    }

    final reason = data['reason']?.toString().trim();
    if (reason != null && reason.isNotEmpty) {
      _cancellationController.add(reason);
    }

    final cancelledBy = data['cancelledBy']?.toString().trim();
    if (cancelledBy != null && cancelledBy.isNotEmpty) {
      _cancelledByController.add(cancelledBy);
    }

    final status = data['status']?.toString();
    if (status != null && status.isNotEmpty) {
      _orderStatusController.add(status);
    }
  }

  /// True si el evento es del pedido que seguimos (o si no trae orderId, para no
  /// perder eventos legacy). El backend manda `orderId` en todos sus payloads.
  bool _isForTrackedOrder(Map<String, dynamic> data) {
    final incoming = data['orderId']?.toString();
    if (incoming == null || _trackedOrderId == null) {
      return true;
    }
    return incoming == _trackedOrderId;
  }

  Map<String, dynamic>? _extractOrderMap(Map<String, dynamic> raw) {
    if (_looksLikeOrder(raw)) {
      return raw;
    }

    for (final key in const ['order', 'data', 'result']) {
      final candidate = _toMap(raw[key]);
      if (candidate != null && _looksLikeOrder(candidate)) {
        return candidate;
      }

      final nested = candidate == null ? null : _toMap(candidate['order']);
      if (nested != null && _looksLikeOrder(nested)) {
        return nested;
      }
    }

    return null;
  }

  bool _looksLikeOrder(Map<String, dynamic> map) {
    return map.containsKey('order_id') ||
        map.containsKey('orderId') ||
        map.containsKey('id') ||
        map.containsKey('order_items') ||
        map.containsKey('items') ||
        map.containsKey('status');
  }

  Map<String, dynamic>? _toMap(dynamic raw) {
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return raw.map(
        (key, value) => MapEntry(key.toString(), value),
      );
    }
    return null;
  }

  int? _toInt(dynamic value) {
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  double? _toDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }
    if (value is String) {
      return double.tryParse(value);
    }
    return null;
  }
}
