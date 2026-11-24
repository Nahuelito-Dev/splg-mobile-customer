import 'package:flutter_test/flutter_test.dart';
import 'package:splg_customer/domain/order_revisit.dart';
import 'package:splg_customer/services/order_revisit_service.dart';
import 'package:splg_customer/services/order_tracking_service.dart';

import '../helpers/fake_http.dart';

const _proposed = {
  'orderId': 'o1',
  'status': 'proposed',
  'failedVisitCount': 1,
  'scheduledDate': '2026-11-26',
  'timeSlotId': 'm',
  'timeSlotName': 'Mañana',
  'windowStart': '09:00:00',
  'windowEnd': '13:00:00',
  'canRespond': true,
};

void main() {
  group('OrderRevisit', () {
    test('la propuesta con su día y franja, tal como la manda el back', () {
      final r = OrderRevisit.fromJson(_proposed);
      expect(r.exists, isTrue);
      expect(r.isProposed, isTrue);
      expect(r.canRespond, isTrue);
      expect(r.when, 'el jueves 26/11 entre las 09:00 y las 13:00');
    });

    test('sin franja muestra sólo el día; sin día, nada', () {
      expect(
          OrderRevisit.fromJson(const {
            'status': 'confirmed',
            'scheduledDate': '2026-11-27',
          }).when,
          'el viernes 27/11');
      final waiting = OrderRevisit.fromJson(const {
        'status': 'awaiting_admin',
        'failedVisitCount': 2,
        'scheduledDate': null,
        'canRespond': false,
      });
      expect(waiting.awaitsDistributor, isTrue);
      expect(waiting.when, isNull);
      expect(waiting.canRespond, isFalse);
    });

    test('un pedido sin visitas fallidas no tiene nueva visita', () {
      final none = OrderRevisit.fromJson(
          const {'status': null, 'failedVisitCount': 0, 'canRespond': false});
      expect(none.exists, isFalse);
      expect(none.isConfirmed, isFalse);
    });

    test('las opciones se leen con la forma del back', () {
      final day = RevisitDay.fromJson(const {
        'date': '2026-11-26',
        'slots': [
          {
            'timeSlotId': 't',
            'name': 'Tarde',
            'startTime': '14:00:00',
            'endTime': '18:00:00',
            'remaining': 2,
          }
        ],
      });
      expect(day.label, 'jueves 26/11');
      expect(day.slots.single.label, 'Tarde · 14:00 a 18:00');
      expect(revisitDayLabel('mal'), 'mal');
    });
  });

  group('OrderRevisitService', () {
    OrderRevisitService service({String? token = 'tok'}) =>
        OrderRevisitService(token: () async => token);

    test('lee la nueva visita de la v3 con el token', () async {
      final log = fakeHttp((_) => const FakeReply(200, _proposed));
      final r = await service().fetch('o1');
      expect(log.single.method, 'GET');
      expect(log.single.path, endsWith('/api/v3/orders/o1/revisit'));
      expect(log.single.headers['Authorization'], 'Bearer tok');
      expect(r.ok, isTrue);
      expect(r.data!.scheduledDate, '2026-11-26');
    });

    test('las opciones salen de /revisit/options', () async {
      final log = fakeHttp((_) => const FakeReply(200, [
            {'date': '2026-11-26', 'slots': []},
          ]));
      final r = await service().options('o1');
      expect(log.single.path, endsWith('/api/v3/orders/o1/revisit/options'));
      expect(r.data!.single.date, '2026-11-26');
    });

    test('«Me sirve» postea a /accept con Idempotency-Key', () async {
      final log = fakeHttp(
          (_) => FakeReply(200, {..._proposed, 'status': 'confirmed'}));
      final r = await service().accept('o1');
      expect(log.single.method, 'POST');
      expect(log.single.path, endsWith('/api/v3/orders/o1/revisit/accept'));
      expect(log.single.headers['Idempotency-Key'], isNotEmpty);
      expect(r.data!.isConfirmed, isTrue);
    });

    test('elegir otro día manda el día y la franja', () async {
      final log = fakeHttp(
          (_) => FakeReply(200, {..._proposed, 'status': 'confirmed'}));
      await service().choose('o1', date: '2026-11-27', timeSlotId: 't');
      expect(log.single.path, endsWith('/api/v3/orders/o1/revisit/choose'));
      expect(
          log.single.body, {'scheduledDate': '2026-11-27', 'timeSlotId': 't'});
    });

    test('un 409 del back vuelve como falla con su texto: nunca es éxito',
        () async {
      fakeHttp((_) => const FakeReply(409, {
            'statusCode': 409,
            'message': 'Esa franja ya no tiene lugar ese día: elegí otra',
            'code': 'REVISIT_SLOT_NOT_AVAILABLE',
          }));
      final r =
          await service().choose('o1', date: '2026-11-27', timeSlotId: 't');
      expect(r.ok, isFalse);
      expect(r.message, 'Esa franja ya no tiene lugar ese día: elegí otra');
      expect(r.status, 409);
    });

    test(
        'sin respuesta, el reintento de la misma elección reusa la clave; '
        'otra elección lleva otra', () async {
      var calls = 0;
      final log = fakeHttp((_) => ++calls == 1
          ? const FakeReply.networkError()
          : const FakeReply(200, _proposed));
      final s = service();
      expect((await s.choose('o1', date: '2026-11-27', timeSlotId: 't')).ok,
          isFalse);
      await s.choose('o1', date: '2026-11-27', timeSlotId: 't');
      await s.choose('o1', date: '2026-11-28', timeSlotId: 't');
      final keys = [for (final r in log) r.headers['Idempotency-Key']];
      expect(keys[0], keys[1]);
      expect(keys[2], isNot(keys[0]));
    });

    test('sin sesión no llama al back', () async {
      final log = fakeHttp((_) => const FakeReply(200, _proposed));
      final r = await service(token: null).accept('o1');
      expect(r.ok, isFalse);
      expect(log, isEmpty);
    });
  });

  group('avisos en vivo de la nueva visita', () {
    test(
        '`order:rescheduled` y `order:delivery-failed` del pedido en '
        'seguimiento piden releer el pedido y su nueva visita', () async {
      final s = OrderTrackingService();
      var revisits = 0;
      var changes = 0;
      s.revisitChanges.listen((_) => revisits++);
      s.orderChanges.listen((_) => changes++);
      s.subscribeToOrder(
          orderId: 'o1', customerId: 'c1', tokenProvider: () async => 'tok');
      s.onRevisitChanged({'orderId': 'o1', 'scheduledDate': '2026-11-26'});
      s.onRevisitChanged({'orderId': 'o1', 'attempt': 2});
      s.onRevisitChanged({'orderId': 'otro'});
      s.onRevisitChanged(null);
      await Future<void>.delayed(Duration.zero);
      expect(revisits, 2);
      expect(changes, 2);
    });
  });
}
