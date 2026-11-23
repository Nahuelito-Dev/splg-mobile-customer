import 'package:flutter/material.dart';
import 'package:splg_lib/splg_lib.dart';

/// «Tu código de entrega»: los 6 dígitos que el cliente le dice al chofer cuando
/// llega. No se confirma nada desde acá; si el chofer agota los intentos se
/// ofrece generar otro.
class DeliveryCodeCard extends StatelessWidget {
  const DeliveryCodeCard({
    super.key,
    required this.code,
    this.loading = false,
    this.error,
    this.wrongCodeNotice,
    this.blocked = false,
    this.regenerating = false,
    this.onRetry,
    this.onRegenerate,
  });

  /// Los 6 dígitos sin separar; null mientras se carga o si no se pudo.
  final String? code;
  final bool loading;

  /// Por qué no hay código (texto listo para mostrar).
  final String? error;

  /// Aviso de un intento fallido del chofer.
  final String? wrongCodeNotice;

  /// El chofer agotó los intentos.
  final bool blocked;
  final bool regenerating;
  final VoidCallback? onRetry;
  final VoidCallback? onRegenerate;

  /// `123456` -> `123 456`.
  static String grouped(String code) =>
      code.length == 6 ? '${code.substring(0, 3)} ${code.substring(3)}' : code;

  /// Lo que lee el lector de pantalla: dígito por dígito.
  static String spokenDigits(String code) => code.split('').join(', ');

  @override
  Widget build(BuildContext context) {
    final type = SplgType.of(context);
    final brasa = context.brasa;
    final code = this.code;
    return Container(
      key: const Key('tracking-delivery-code-card'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: brasa.primarySoft,
        border: Border.all(color: brasa.outline),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Tu código de entrega', style: type.subtitle),
          const SizedBox(height: 8),
          if (code != null)
            Semantics(
              label: 'Tu código de entrega: ${spokenDigits(code)}',
              child: ExcludeSemantics(
                child: Center(
                  child: Text(
                    grouped(code),
                    key: const Key('tracking-delivery-code'),
                    style: type.amount.copyWith(
                      fontSize: 40,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 6,
                    ),
                  ),
                ),
              ),
            )
          else if (loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else ...[
            Text(
              error ?? 'No pudimos traer tu código.',
              key: const Key('tracking-delivery-code-error'),
              style: type.body.copyWith(color: brasa.danger),
            ),
            if (onRetry != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const Key('tracking-delivery-code-retry'),
                  onPressed: onRetry,
                  child: const Text('Reintentar'),
                ),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            'Decíselo al chofer cuando llegue. No lo compartas antes.',
            key: const Key('tracking-delivery-code-hint'),
            style: type.body,
          ),
          if (wrongCodeNotice != null && !blocked) ...[
            const SizedBox(height: 8),
            _Notice(
              key: const Key('tracking-delivery-code-wrong'),
              text: wrongCodeNotice!,
              color: brasa.warn,
              background: brasa.warnSoft,
            ),
          ],
          if (blocked) ...[
            const SizedBox(height: 8),
            _Notice(
              key: const Key('tracking-delivery-code-blocked'),
              text:
                  'El chofer agotó los intentos con este código. Generá uno nuevo y volvé a decírselo.',
              color: brasa.danger,
              background: brasa.dangerSoft,
            ),
            const SizedBox(height: 8),
            SplgButton(
              key: const Key('tracking-delivery-code-regenerate'),
              title: 'Generar otro código',
              loading: regenerating,
              onPressed: onRegenerate,
            ),
          ],
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({
    super.key,
    required this.text,
    required this.color,
    required this.background,
  });

  final String text;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: background,
          border: Border.all(color: color),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
        ),
      ),
    );
  }
}
