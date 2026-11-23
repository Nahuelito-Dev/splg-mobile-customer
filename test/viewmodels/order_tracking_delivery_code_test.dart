import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';
import 'package:splg_customer/app/app.locator.dart';
import 'package:splg_customer/services/customer_service.dart';
import 'package:splg_customer/services/order_tracking_service.dart';
import 'package:splg_customer/ui/views/order_tracking/order_tracking_viewmodel.dart';

import '../helpers/fixtures.dart';
import '../helpers/test_helpers.dart';
import '../helpers/test_helpers.mocks.dart';

DeliveryCodeOutcome _ok(String code,
        {int attempts = 0, bool blocked = false}) =>
    DeliveryCodeOutcome(
      DeliveryCodeResult.success,
      info: DeliveryCodeInfo(code: code, attempts: attempts, blocked: blocked),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockOrderTrackingService tracking;
  late StreamController<String> statuses;
  late StreamController<DeliveryCodeFailure> failures;
  late StreamController<void> blocks;
  Map<String, dynamic>? server;

  setUp(() {
    registerServices();
    tracking = locator<OrderTrackingService>() as MockOrderTrackingService;
    final customers = locator<CustomerService>() as MockCustomerService;
    when(customers.token).thenAnswer((_) async => 'tok');
    when(customers.customer).thenReturn(customerWith());
    statuses = StreamController<String>.broadcast();
    failures = StreamController<DeliveryCodeFailure>.broadcast();
    blocks = StreamController<void>.broadcast();
    when(tracking.driverUpdates).thenAnswer((_) => const Stream.empty());
    when(tracking.orderStatusUpdates).thenAnswer((_) => statuses.stream);
    when(tracking.deliveryCodeFailures).thenAnswer((_) => failures.stream);
    when(tracking.deliveryCodeBlocks).thenAnswer((_) => blocks.stream);
    when(tracking.driverLocationUpdates)
        .thenAnswer((_) => const Stream.empty());
    when(tracking.fetchDriverPhoto('o1', 'tok'))
        .thenAnswer((_) async => const DriverPhotoLookup());
    when(tracking.fetchOrderById('o1', 'tok')).thenAnswer((_) async => server);
    when(tracking.fetchDeliveryCode('o1', 'tok'))
        .thenAnswer((_) async => _ok('482913'));
    server = {'status': 'accepted'};
  });

  tearDown(() {
    statuses.close();
    failures.close();
    blocks.close();
    locator.reset();
  });

  OrderTrackingViewModel vm() => OrderTrackingViewModel(
        orderId: 'o1',
        pollInterval: const Duration(hours: 1),
        iconLoader: () async => null,
      );

  Future<void> pump() => Future<void>.delayed(Duration.zero);

  test('aceptado: carga el código con el GET v3', () async {
    final model = vm();
    await model.initialize();
    await pump();

    expect(model.showDeliveryCode, isTrue);
    expect(model.deliveryCode, '482913');
    verify(tracking.fetchDeliveryCode('o1', 'tok')).called(1);
    model.dispose();
  });

  test('al pasar a en camino se vuelve a pedir el código', () async {
    final model = vm();
    await model.initialize();
    await pump();
    when(tracking.fetchDeliveryCode('o1', 'tok'))
        .thenAnswer((_) async => _ok('999000'));

    server = {'status': 'on_the_way'};
    statuses.add('on_the_way');
    await pump();
    await pump();

    expect(model.deliveryCode, '999000');
    verify(tracking.fetchDeliveryCode('o1', 'tok')).called(2);
    model.dispose();
  });

  test('pedido pendiente: ni se pide ni se muestra', () async {
    server = {'status': 'pending'};
    final model = vm();
    await model.initialize();
    await pump();

    expect(model.showDeliveryCode, isFalse);
    expect(model.deliveryCode, isNull);
    verifyNever(tracking.fetchDeliveryCode(any, any));
    model.dispose();
  });

  test('409 sin código: se muestra el texto del servicio, no un código',
      () async {
    when(tracking.fetchDeliveryCode('o1', 'tok')).thenAnswer((_) async =>
        const DeliveryCodeOutcome(DeliveryCodeResult.notAvailable,
            message: OrderTrackingService.notAvailableText));
    final model = vm();
    await model.initialize();
    await pump();

    expect(model.deliveryCode, isNull);
    expect(model.deliveryCodeError, OrderTrackingService.notAvailableText);
    model.dispose();
  });

  test('el chofer erra: aviso con los intentos que quedan', () async {
    final model = vm();
    await model.initialize();
    await pump();

    failures.add(const DeliveryCodeFailure(attempts: 2, remaining: 3));
    await pump();

    expect(model.wrongCodeNotice,
        'El chofer ingresó un código incorrecto (te quedan 3 intentos).');
    expect(model.deliveryCodeBlocked, isFalse);
    model.dispose();
  });

  test('con 1 intento restante el texto va en singular', () {
    expect(OrderTrackingViewModel.wrongCodeText(1),
        'El chofer ingresó un código incorrecto (te queda 1 intento).');
  });

  test('bloqueo: se ofrece generar otro y el nuevo reemplaza al anterior',
      () async {
    when(tracking.regenerateDeliveryCode('o1', 'tok'))
        .thenAnswer((_) async => _ok('111222'));
    final model = vm();
    await model.initialize();
    await pump();

    blocks.add(null);
    await pump();
    expect(model.deliveryCodeBlocked, isTrue);

    await model.regenerateDeliveryCode();

    expect(model.deliveryCode, '111222');
    expect(model.deliveryCodeBlocked, isFalse);
    expect(model.wrongCodeNotice, isNull);
    verify(tracking.regenerateDeliveryCode('o1', 'tok')).called(1);
    model.dispose();
  });

  test('regenerar rechazado: sigue bloqueado y se muestra el motivo', () async {
    when(tracking.regenerateDeliveryCode('o1', 'tok')).thenAnswer((_) async =>
        const DeliveryCodeOutcome(DeliveryCodeResult.failed,
            message: 'No se pudo generar el código.'));
    final model = vm();
    await model.initialize();
    await pump();
    blocks.add(null);
    await pump();

    await model.regenerateDeliveryCode();

    expect(model.deliveryCode, '482913');
    expect(model.deliveryCodeBlocked, isTrue);
    expect(model.deliveryCodeError, 'No se pudo generar el código.');
    model.dispose();
  });

  test('order:delivered: el código desaparece y el pedido queda entregado',
      () async {
    final model = vm();
    await model.initialize();
    await pump();

    statuses.add('delivered');
    await pump();

    expect(model.isDelivered, isTrue);
    expect(model.showDeliveryCode, isFalse);
    expect(model.deliveryCode, isNull);
    model.dispose();
  });
}
