import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:splg_customer/core/network/api_result.dart';
import 'package:splg_customer/services/order_tracking_service.dart';

import '../helpers/fake_http.dart';

void main() {
  late OrderTrackingService service;

  setUp(() => service = OrderTrackingService());

  group('código de entrega (v3)', () {
    test('GET trae el código, los intentos y el bloqueo', () async {
      final log = fakeHttp((_) => const FakeReply(200, {
            'orderId': 'o1',
            'deliveryCode': '482913',
            'attempts': 2,
            'blocked': false,
          }));

      final out = await service.fetchDeliveryCode('o1', 'tok');

      expect(out.isSuccess, isTrue);
      expect(out.info!.code, '482913');
      expect(out.info!.attempts, 2);
      expect(out.info!.blocked, isFalse);
      expect(log.single.method, 'GET');
      expect(log.single.path, endsWith('/api/v3/orders/o1/delivery-code'));
    });

    test('un 409 ORDER_WITHOUT_DELIVERY_CODE es "sin código", no un error',
        () async {
      fakeHttp((_) => const FakeReply(409, {
            'code': 'ORDER_WITHOUT_DELIVERY_CODE',
            'message': 'El pedido no tiene código',
          }));

      final out = await service.fetchDeliveryCode('o1', 'tok');

      expect(out.result, DeliveryCodeResult.notAvailable);
      expect(out.info, isNull);
      expect(out.message, OrderTrackingService.notAvailableText);
    });

    test('sin red, sesión vencida y 5xx se distinguen', () async {
      fakeHttp((_) => const FakeReply.networkError());
      expect((await service.fetchDeliveryCode('o1', 'tok')).result,
          DeliveryCodeResult.networkError);
      fakeHttp((_) => const FakeReply(401, {'message': 'x'}));
      expect((await service.fetchDeliveryCode('o1', 'tok')).result,
          DeliveryCodeResult.sessionExpired);
      fakeHttp((_) => const FakeReply(500, {'message': 'x'}));
      expect((await service.fetchDeliveryCode('o1', 'tok')).result,
          DeliveryCodeResult.failed);
    });

    test('un 200 sin código no se toma por éxito', () async {
      fakeHttp((_) => const FakeReply(200, {'orderId': 'o1'}));
      final out = await service.fetchDeliveryCode('o1', 'tok');
      expect(out.result, DeliveryCodeResult.failed);
    });

    test('regenerar hace POST y devuelve el código nuevo', () async {
      final log = fakeHttp((_) => const FakeReply(201, {
            'orderId': 'o1',
            'deliveryCode': '111222',
            'attempts': 0,
            'blocked': false,
          }));

      final out = await service.regenerateDeliveryCode('o1', 'tok');

      expect(out.isSuccess, isTrue);
      expect(out.info!.code, '111222');
      expect(log.single.method, 'POST');
      expect(log.single.path,
          endsWith('/api/v3/orders/o1/delivery-code/regenerate'));
    });

    test('regenerar con el pedido fuera de en camino (409) no hay código',
        () async {
      fakeHttp((_) => const FakeReply(409, {
            'code': 'ORDER_WITHOUT_DELIVERY_CODE',
            'message': 'x',
          }));
      final out = await service.regenerateDeliveryCode('o1', 'tok');
      expect(out.result, DeliveryCodeResult.notAvailable);
    });
  });

  group('fetchOrderById', () {
    test('404 y 410 no se reintentan: el pedido ya no está', () async {
      for (final status in [404, 410]) {
        fakeHttp((_) => FakeReply(status, {'message': 'x'}));
        await expectLater(
            service.fetchOrderById('o1', 'tok'),
            throwsA(isA<LoadFailure>()
                .having((f) => f.retryable, 'retryable', false)));
      }
    });

    test('red y 5xx dan null (se puede reintentar)', () async {
      fakeHttp((_) => const FakeReply.networkError());
      expect(await service.fetchOrderById('o1', 'tok'), isNull);
      fakeHttp((_) => const FakeReply(503, {'message': 'x'}));
      expect(await service.fetchOrderById('o1', 'tok'), isNull);
    });
  });

  group('auth del socket', () {
    Future<Map<String, dynamic>> handshake(
        void Function(void Function(Map<String, dynamic>)) auth) {
      final out = Completer<Map<String, dynamic>>();
      auth(out.complete);
      return out.future;
    }

    test('pide el token en cada conexión, no uno solo al abrir', () async {
      var n = 0;
      final auth = OrderTrackingService.authFor(() async => 'tok-${++n}');

      expect(await handshake(auth), {'token': 'tok-1'});
      expect(await handshake(auth), {'token': 'tok-2'});
    });

    test('sin token manda el handshake vacío en vez de romper', () async {
      final auth = OrderTrackingService.authFor(() async => null);
      expect(await handshake(auth), isEmpty);

      final failing = OrderTrackingService.authFor(() async => throw 'boom');
      expect(await handshake(failing), isEmpty);
    });
  });

  group('eventos del socket', () {
    test('order:cancelled: el motivo (reason) sale antes que el estado',
        () async {
      final out = <String>[];
      service.cancellationReasons.listen((r) => out.add('reason:$r'));
      service.orderStatusUpdates.listen((s) => out.add('status:$s'));

      service.onOrderStatusUpdate({
        'orderId': 'o1',
        'status': 'cancelled',
        'reason': 'Cancelado por customer',
      });
      await Future<void>.delayed(Duration.zero);

      expect(out, ['reason:Cancelado por customer', 'status:cancelled']);
    });

    test('order:searching-driver llega como estado pendiente', () async {
      final out = <String>[];
      service.orderStatusUpdates.listen(out.add);

      service.onOrderStatusUpdate({'orderId': 'o1', 'status': 'pending'});
      await Future<void>.delayed(Duration.zero);

      expect(out, ['pending']);
    });

    test('order:delivery-code-failed trae intentos y los que quedan', () async {
      final out = <DeliveryCodeFailure>[];
      service.deliveryCodeFailures.listen(out.add);

      service.onDeliveryCodeFailed(
          {'orderId': 'o1', 'attempts': 2, 'remaining': 3});
      await Future<void>.delayed(Duration.zero);

      expect(out.single.attempts, 2);
      expect(out.single.remaining, 3);
    });

    test('order:delivery-code-blocked avisa el bloqueo', () async {
      var bloqueos = 0;
      service.deliveryCodeBlocks.listen((_) => bloqueos++);

      service.onDeliveryCodeBlocked({'orderId': 'o1'});
      await Future<void>.delayed(Duration.zero);

      expect(bloqueos, 1);
    });

    test('order:arrived avisa que el repartidor llegó', () async {
      var llegadas = 0;
      service.arrivedUpdates.listen((_) => llegadas++);

      service.onArrived({'orderId': 'o1', 'driverName': 'Juan'});
      await Future<void>.delayed(Duration.zero);

      expect(llegadas, 1);
    });

    test('order:express-degraded avisa que pasó al reparto común', () async {
      var avisos = 0;
      service.expressDegradedUpdates.listen((_) => avisos++);

      service.onExpressDegraded({'orderId': 'o1', 'surchargeRemoved': true});
      await Future<void>.delayed(Duration.zero);

      expect(avisos, 1);
    });

    test(
        'order:updated, payment-approved y payment-refunded piden releer el pedido',
        () async {
      var avisos = 0;
      service.orderChanges.listen((_) => avisos++);

      service.onOrderChanged({'orderId': 'o1', 'totalAmount': 100});
      service.onOrderChanged({'orderId': 'o1', 'status': 'approved'});
      service.onOrderChanged('basura');
      await Future<void>.delayed(Duration.zero);

      expect(avisos, 2);
    });

    test('la ubicación del chofer se lee de lat y lng', () async {
      final out = <DriverLocationUpdate>[];
      service.driverLocationUpdates.listen(out.add);

      service.onDriverLocationUpdate(
          {'orderId': 'o1', 'lat': -27.3, 'lng': -55.9});
      service.onDriverLocationUpdate(
          {'orderId': 'o1', 'latitude': 1, 'longitude': 2});
      await Future<void>.delayed(Duration.zero);

      expect(out, hasLength(1));
      expect(out.single.lat, -27.3);
    });
  });

  group('cortes del servidor', () {
    late OrderTrackingService service;
    setUp(() => service = OrderTrackingService());

    test('con el token vencido reconecta una sola vez', () {
      service.onSessionExpired({});
      expect(
          service.takeReconnectAfterDisconnect('io server disconnect'), isTrue);
      expect(service.takeReconnectAfterDisconnect('io server disconnect'),
          isFalse);
    });

    test('con el acceso revocado no reconecta', () {
      service.onSessionExpired({});
      service.onAccessRevoked({'motivo': 'bloqueo'});
      expect(service.takeReconnectAfterDisconnect('io server disconnect'),
          isFalse);
    });

    test('sin aviso, un corte del servidor no reconecta', () {
      expect(service.takeReconnectAfterDisconnect('io server disconnect'),
          isFalse);
    });

    test('los cortes de red los reintenta socket.io, no la app', () {
      service.onSessionExpired({});
      expect(service.takeReconnectAfterDisconnect('transport close'), isFalse);
    });
  });
}
