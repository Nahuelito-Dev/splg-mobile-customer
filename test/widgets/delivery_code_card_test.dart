import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splg_customer/ui/views/order_tracking/widgets/delivery_code_card.dart';
import 'package:splg_lib/theme/app_theme.dart';

Future<void> _pump(WidgetTester t, DeliveryCodeCard card,
    {ThemeData? theme}) async {
  t.view.physicalSize = const Size(393, 852);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(MaterialApp(
    theme: theme ?? AppTheme.lightTheme,
    home:
        Scaffold(body: Padding(padding: const EdgeInsets.all(12), child: card)),
  ));
}

void main() {
  testWidgets('muestra los 6 dígitos agrupados 3+3 y la consigna', (t) async {
    await _pump(t, const DeliveryCodeCard(code: '482913'));

    expect(find.text('Tu código de entrega'), findsOneWidget);
    expect(find.text('482 913'), findsOneWidget);
    expect(
        find.text('Decíselo al chofer cuando llegue. No lo compartas antes.'),
        findsOneWidget);
    expect(find.byKey(const Key('tracking-delivery-code-regenerate')),
        findsNothing);
  });

  testWidgets('el lector de pantalla lo dice dígito por dígito', (t) async {
    final handle = t.ensureSemantics();
    await _pump(t, const DeliveryCodeCard(code: '482913'));

    expect(find.bySemanticsLabel('Tu código de entrega: 4, 8, 2, 9, 1, 3'),
        findsOneWidget);
    handle.dispose();
  });

  testWidgets('código mal ingresado: aviso con los intentos', (t) async {
    await _pump(
      t,
      const DeliveryCodeCard(
        code: '482913',
        wrongCodeNotice:
            'El chofer ingresó un código incorrecto (te quedan 3 intentos).',
      ),
    );

    expect(
        find.byKey(const Key('tracking-delivery-code-wrong')), findsOneWidget);
    expect(find.textContaining('te quedan 3 intentos'), findsOneWidget);
  });

  testWidgets('bloqueado: ofrece «Generar otro código» y lo dispara',
      (t) async {
    var generados = 0;
    await _pump(
      t,
      DeliveryCodeCard(
        code: '482913',
        blocked: true,
        onRegenerate: () => generados++,
      ),
    );

    await t.tap(find.text('Generar otro código'));
    expect(generados, 1);
    expect(find.byKey(const Key('tracking-delivery-code-blocked')),
        findsOneWidget);
  });

  testWidgets('sin código: muestra el motivo y reintenta', (t) async {
    var reintentos = 0;
    await _pump(
      t,
      DeliveryCodeCard(
        code: null,
        error: 'Sin conexión.',
        onRetry: () => reintentos++,
      ),
    );

    expect(find.text('Sin conexión.'), findsOneWidget);
    await t.tap(find.text('Reintentar'));
    expect(reintentos, 1);
  });

  testWidgets('se ve en el tema oscuro', (t) async {
    await _pump(t, const DeliveryCodeCard(code: '000111'),
        theme: AppTheme.darkTheme);
    expect(find.text('000 111'), findsOneWidget);
  });
}
