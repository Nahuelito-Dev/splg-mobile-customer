import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splg_customer/domain/order_revisit.dart';
import 'package:splg_customer/ui/widgets/revisit/revisit_card.dart';
import 'package:splg_customer/ui/widgets/revisit/revisit_card_model.dart';
import 'package:splg_lib/splg_lib.dart';

import '../helpers/test_helpers.dart';

const _proposed = OrderRevisit(
  status: 'proposed',
  failedVisitCount: 1,
  scheduledDate: '2026-11-26',
  timeSlotId: 'm',
  timeSlotName: 'Mañana',
  windowStart: '09:00:00',
  windowEnd: '13:00:00',
  canRespond: true,
);

const _days = [
  RevisitDay(date: '2026-11-26', slots: [
    RevisitSlot(
        timeSlotId: 'm',
        name: 'Mañana',
        startTime: '09:00:00',
        endTime: '13:00:00',
        remaining: 3),
  ]),
  RevisitDay(date: '2026-11-27', slots: [
    RevisitSlot(
        timeSlotId: 't',
        name: 'Tarde',
        startTime: '14:00:00',
        endTime: '18:00:00',
        remaining: 2),
    RevisitSlot(
        timeSlotId: 'n',
        name: 'Noche',
        startTime: '18:00:00',
        endTime: '21:00:00',
        remaining: 1),
  ]),
];

void main() {
  late FakeOrderRevisitService service;
  late StreamController<void> changes;

  setUp(() {
    service = FakeOrderRevisitService(revisit: _proposed, days: _days);
    changes = StreamController<void>.broadcast();
  });
  tearDown(() => changes.close());

  Future<RevisitCardModel> ready() async {
    final m = RevisitCardModel(
        orderId: 'o1', service: service, changes: changes.stream);
    await m.initialize();
    return m;
  }

  group('RevisitCardModel', () {
    test('un pedido sin visitas fallidas no muestra nada', () async {
      service.revisit = null;
      final m = await ready();
      expect(m.visible, isFalse);
      expect(m.canRespond, isFalse);
      m.dispose();
    });

    test('la propuesta: «No te encontramos», con el día y la franja del back',
        () async {
      final m = await ready();
      expect(m.visible, isTrue);
      expect(m.canRespond, isTrue);
      expect(m.title, 'No te encontramos');
      expect(
          m.message,
          'Pasamos y no pudimos entregarte el pedido. Volvemos el jueves '
          '26/11 entre las 09:00 y las 13:00.');
      m.dispose();
    });

    test('«Me sirve»: queda confirmada y ya no se puede contestar', () async {
      final m = await ready();
      await m.accept();
      expect(service.accepts, 1);
      expect(m.revisit!.isConfirmed, isTrue);
      expect(m.canRespond, isFalse);
      expect(m.title, 'Nueva fecha de entrega');
      expect(m.message, 'Pasamos el jueves 26/11 entre las 09:00 y las 13:00.');
      expect(m.notice, '¡Listo! Quedó confirmada la nueva visita.');
      // Ya confirmada, otro toque no vuelve a llamar.
      await m.accept();
      expect(service.accepts, 1);
      m.dispose();
    });

    test('si el back rechaza el «Me sirve» se muestra y nada cambia', () async {
      service.rejection =
          'La nueva visita de este pedido ya no se puede cambiar';
      final m = await ready();
      await m.accept();
      expect(
          m.problem, 'La nueva visita de este pedido ya no se puede cambiar');
      expect(m.revisit!.isProposed, isTrue);
      expect(m.notice, isNull);
      m.dispose();
    });

    test(
        '«Elegir otro día y horario»: lee los días del back, arranca en el '
        'propuesto y guarda el elegido', () async {
      final m = await ready();
      await m.startChoosing();
      expect(service.optionReads, 1);
      expect(m.choosing, isTrue);
      expect(m.day, '2026-11-26');
      expect(m.timeSlotId, 'm');
      m.setDay('2026-11-27');
      expect(m.slots.map((s) => s.timeSlotId), ['t', 'n']);
      expect(m.timeSlotId, 't');
      m.setTimeSlot('n');
      await m.saveChoice();
      expect(service.choices, [('2026-11-27', 'n')]);
      expect(m.choosing, isFalse);
      expect(m.revisit!.isConfirmed, isTrue);
      expect(
          m.message, 'Pasamos el viernes 27/11 entre las 18:00 y las 21:00.');
      expect(m.notice, '¡Listo! Cambiamos la visita.');
      m.dispose();
    });

    test(
        'si la franja se llenó, el back lo dice: se muestra, se releen los '
        'días y la propuesta sigue como estaba', () async {
      final m = await ready();
      await m.startChoosing();
      service.rejection = 'Esa franja ya no tiene lugar ese día: elegí otra';
      await m.saveChoice();
      expect(m.problem, 'Esa franja ya no tiene lugar ese día: elegí otra');
      expect(m.choosing, isTrue);
      expect(service.optionReads, 2);
      expect(m.revisit!.isProposed, isTrue);
      m.dispose();
    });

    test('sin días con lugar no hay qué confirmar; volver cierra el selector',
        () async {
      service.days = const [];
      final m = await ready();
      await m.startChoosing();
      expect(m.noOptions, isTrue);
      expect(m.canSaveChoice, isFalse);
      await m.saveChoice();
      expect(service.choices, isEmpty);
      m.cancelChoosing();
      expect(m.choosing, isFalse);
      m.dispose();
    });

    test('si no se pueden leer los días muestra el error y deja reintentar',
        () async {
      service.optionsFailure = 'Sin conexión. Probá de nuevo.';
      final m = await ready();
      await m.startChoosing();
      expect(m.optionsError, 'Sin conexión. Probá de nuevo.');
      expect(m.noOptions, isFalse);
      service.optionsFailure = null;
      await m.loadOptions();
      expect(m.optionsError, isNull);
      expect(m.days, hasLength(2));
      m.dispose();
    });

    test('con la decisión en la distribuidora no hay botones ni fecha',
        () async {
      service.revisit =
          const OrderRevisit(status: 'awaiting_admin', failedVisitCount: 2);
      final m = await ready();
      expect(m.canRespond, isFalse);
      expect(m.title, 'No pudimos entregarte el pedido');
      expect(m.message, contains('La distribuidora se va a comunicar'));
      await m.startChoosing();
      expect(m.choosing, isFalse);
      m.dispose();
    });

    test('un aviso en vivo vuelve a leer la nueva visita', () async {
      service.revisit = null;
      final m = await ready();
      expect(m.visible, isFalse);
      service.revisit = _proposed;
      changes.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(service.fetches, 2);
      expect(m.visible, isTrue);
      m.dispose();
    });

    test('si falla la relectura queda lo que ya se mostraba', () async {
      final m = await ready();
      service.fetchFails = true;
      await m.load();
      expect(m.revisit!.isProposed, isTrue);
      m.dispose();
    });
  });

  group('RevisitCard', () {
    Future<void> pump(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            child: RevisitCard(
                orderId: 'o1', service: service, changes: changes.stream),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('sin visita fallida no dibuja la tarjeta', (tester) async {
      service.revisit = null;
      await pump(tester);
      expect(find.byKey(const Key('revisit-card')), findsNothing);
    });

    testWidgets('muestra el aviso con «Me sirve» y «Elegir otro día y horario»',
        (tester) async {
      await pump(tester);
      expect(find.text('No te encontramos'), findsOneWidget);
      expect(
          find.textContaining(
              'Volvemos el jueves 26/11 entre las 09:00 y las 13:00'),
          findsOneWidget);
      expect(find.text('Me sirve'), findsOneWidget);
      expect(find.text('Elegir otro día y horario'), findsOneWidget);

      await tester.tap(find.byKey(const Key('revisit-accept')));
      await tester.pumpAndSettle();
      expect(service.accepts, 1);
      expect(find.text('Nueva fecha de entrega'), findsOneWidget);
      expect(find.byKey(const Key('revisit-accept')), findsNothing);
      expect(find.byKey(const Key('revisit-notice')), findsOneWidget);
    });

    testWidgets('elegir otro día: los días y horarios del back, y confirmar',
        (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('revisit-choose')));
      await tester.pumpAndSettle();
      expect(find.text('jueves 26/11'), findsOneWidget);
      expect(find.text('viernes 27/11'), findsOneWidget);
      await tester.tap(find.byKey(const Key('revisit-day-2026-11-27')));
      await tester.pumpAndSettle();
      expect(find.text('Tarde · 14:00 a 18:00'), findsOneWidget);
      await tester.tap(find.byKey(const Key('revisit-slot-n')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('revisit-save')));
      await tester.pumpAndSettle();
      expect(service.choices, [('2026-11-27', 'n')]);
      expect(find.textContaining('Pasamos el viernes 27/11'), findsOneWidget);
    });

    testWidgets('el rechazo del back se ve en la tarjeta', (tester) async {
      service.rejection =
          'La nueva visita de este pedido ya no se puede cambiar';
      await pump(tester);
      await tester.tap(find.byKey(const Key('revisit-accept')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('revisit-problem')), findsOneWidget);
      expect(find.text('Me sirve'), findsOneWidget);
    });

    testWidgets('si decide la distribuidora no ofrece botones', (tester) async {
      service.revisit =
          const OrderRevisit(status: 'awaiting_admin', failedVisitCount: 2);
      await pump(tester);
      expect(find.text('No pudimos entregarte el pedido'), findsOneWidget);
      expect(find.byKey(const Key('revisit-accept')), findsNothing);
      expect(find.byKey(const Key('revisit-choose')), findsNothing);
    });
  });
}
