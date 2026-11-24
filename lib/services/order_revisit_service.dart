import 'package:splg_customer/app/app.locator.dart';
import 'package:splg_customer/core/config/app_config.dart';
import 'package:splg_customer/core/network/api_client.dart';
import 'package:splg_customer/core/network/api_result.dart';
import 'package:splg_customer/core/network/idempotency.dart';
import 'package:splg_customer/domain/order_revisit.dart';
import 'package:splg_customer/services/customer_service.dart';
import 'package:splg_lib/network/api_error_text.dart';

/// La nueva visita de un pedido que no se pudo entregar (API v3): leerla, ver
/// los días con lugar, aceptarla («Me sirve») o elegir otro día y horario. Un
/// rechazo del back vuelve como [ApiResult.fail] con su texto: nunca se asume
/// que salió bien.
class OrderRevisitService {
  OrderRevisitService({ApiClient? api, Future<String?> Function()? token})
      : _api = api ?? ApiClient(),
        _tokenOverride = token;

  final ApiClient _api;
  final Future<String?> Function()? _tokenOverride;

  /// Una clave por intención (pedido + acción + elección): el reintento tras
  /// una falla de red lleva la misma y el back no lo aplica dos veces.
  final _keys = IdempotencyKeys();

  Future<String?> _token() =>
      _tokenOverride?.call() ?? locator<CustomerService>().token;

  static String _path(String orderId, [String tail = '']) =>
      '${AppConfig.apiV3Url}orders/$orderId/revisit$tail';

  /// `GET /api/v3/orders/:id/revisit`.
  Future<ApiResult<OrderRevisit>> fetch(String orderId) async {
    final token = await _token();
    if (token == null) return const ApiResult.fail(ApiErrorText.sessionExpired);
    try {
      final res = await _api.get(_path(orderId), token);
      final data = res.data;
      if (data is! Map) return const ApiResult.fail(ApiErrorText.generic);
      return ApiResult.ok(
          OrderRevisit.fromJson(Map<String, dynamic>.from(data)));
    } catch (e) {
      return ApiResult.fromError(e);
    }
  }

  /// `GET /api/v3/orders/:id/revisit/options`: los días con franjas libres.
  Future<ApiResult<List<RevisitDay>>> options(String orderId) async {
    final token = await _token();
    if (token == null) return const ApiResult.fail(ApiErrorText.sessionExpired);
    try {
      final res = await _api.get(_path(orderId, '/options'), token);
      final data = res.data;
      if (data is! List) return const ApiResult.fail(ApiErrorText.generic);
      return ApiResult.ok([
        for (final d in data.whereType<Map>())
          RevisitDay.fromJson(Map<String, dynamic>.from(d)),
      ]);
    } catch (e) {
      return ApiResult.fromError(e);
    }
  }

  /// «Me sirve»: `POST /api/v3/orders/:id/revisit/accept`.
  Future<ApiResult<OrderRevisit>> accept(String orderId) =>
      _respond(orderId, '/accept', const {});

  /// «Elegir otro día y horario»: `POST /api/v3/orders/:id/revisit/choose`.
  Future<ApiResult<OrderRevisit>> choose(
    String orderId, {
    required String date,
    required String timeSlotId,
  }) =>
      _respond(orderId, '/choose',
          {'scheduledDate': date, 'timeSlotId': timeSlotId});

  Future<ApiResult<OrderRevisit>> _respond(
    String orderId,
    String action,
    Map<String, dynamic> body,
  ) async {
    final token = await _token();
    if (token == null) return const ApiResult.fail(ApiErrorText.sessionExpired);
    final intention = '$orderId$action:${body.values.join('/')}';
    ApiResult<OrderRevisit> result;
    try {
      final res = await _api.post(_path(orderId, action), body, token,
          {'Idempotency-Key': _keys.keyFor(intention)});
      final data = res.data;
      result = data is Map
          ? ApiResult.ok(OrderRevisit.fromJson(Map<String, dynamic>.from(data)))
          : const ApiResult.fail(ApiErrorText.generic);
    } catch (e) {
      result = ApiResult.fromError(e);
    }
    _keys.settle(intention, keep: !result.ok && result.keepKey);
    return result;
  }
}
