import 'package:flutter/material.dart';
import 'package:splg_lib/splg_lib.dart';
import 'package:stacked/stacked.dart';

import 'package:splg_customer/services/order_revisit_service.dart';

import 'revisit_card_model.dart';

/// «No te encontramos. Volvemos el jueves 26/11 entre las 09:00 y las 13:00»,
/// con «Me sirve» y «Elegir otro día y horario». No dibuja nada si el pedido
/// no tuvo una entrega fallida. La usan el detalle y el seguimiento del pedido.
class RevisitCard extends StackedView<RevisitCardModel> {
  const RevisitCard({
    required this.orderId,
    this.service,
    this.changes,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final String orderId;

  /// Sólo para pruebas: por omisión, los servicios del locator.
  final OrderRevisitService? service;
  final Stream<void>? changes;

  /// Separación alrededor de la tarjeta cuando hay algo que mostrar.
  final EdgeInsets padding;

  @override
  RevisitCardModel viewModelBuilder(BuildContext context) =>
      RevisitCardModel(orderId: orderId, service: service, changes: changes);

  @override
  void onViewModelReady(RevisitCardModel viewModel) => viewModel.initialize();

  @override
  Widget builder(BuildContext context, RevisitCardModel model, Widget? child) {
    if (!model.visible) return const SizedBox.shrink();
    final type = SplgType.of(context);
    final brasa = context.brasa;
    final waiting = model.revisit!.awaitsDistributor;
    return Padding(
      padding: padding,
      child: Container(
        key: const Key('revisit-card'),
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
            Row(
              children: [
                Icon(waiting ? SplgIcons.error : SplgIcons.calendar,
                    size: 20, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(model.title,
                      key: const Key('revisit-title'), style: type.subtitle),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(model.message,
                key: const Key('revisit-message'), style: type.body),
            if (model.notice != null) ...[
              const SizedBox(height: 8),
              Text(model.notice!,
                  key: const Key('revisit-notice'),
                  style: type.caption.copyWith(
                      color: brasa.success, fontWeight: FontWeight.w700)),
            ],
            if (model.problem != null) ...[
              const SizedBox(height: 8),
              Text(model.problem!,
                  key: const Key('revisit-problem'),
                  style: type.caption.copyWith(color: brasa.danger)),
            ],
            if (model.choosing)
              _Chooser(model: model)
            else if (model.canRespond) ...[
              const SizedBox(height: 12),
              SplgButton(
                key: const Key('revisit-accept'),
                title: 'Me sirve',
                loading: model.accepting,
                onPressed: model.accepting ? null : model.accept,
              ),
              const SizedBox(height: 8),
              SplgButton(
                key: const Key('revisit-choose'),
                title: 'Elegir otro día y horario',
                style: SplgButtonStyle.outlined,
                onPressed: model.accepting ? null : model.startChoosing,
              ),
              const SizedBox(height: 6),
              Text('Si no contestás, queda esta fecha.', style: type.caption),
            ],
          ],
        ),
      ),
    );
  }
}

/// Los días y las franjas que el back ofrece con lugar.
class _Chooser extends StatelessWidget {
  const _Chooser({required this.model});

  final RevisitCardModel model;

  @override
  Widget build(BuildContext context) {
    final type = SplgType.of(context);
    final brasa = context.brasa;
    final Widget body;
    if (model.loadingOptions) {
      body = const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (model.optionsError != null) {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(model.optionsError!,
              key: const Key('revisit-options-error'),
              style: type.caption.copyWith(color: brasa.danger)),
          TextButton(
            key: const Key('revisit-options-retry'),
            onPressed: model.loadOptions,
            child: const Text('Reintentar'),
          ),
        ],
      );
    } else if (model.noOptions) {
      body = Text(
        'No hay días con lugar en las próximas dos semanas. Si la fecha '
        'propuesta no te sirve, escribinos por la ayuda de la app.',
        key: const Key('revisit-no-options'),
        style: type.caption,
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Día', style: type.caption),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final d in model.days)
                ChoiceChip(
                  key: Key('revisit-day-${d.date}'),
                  label: Text(d.label),
                  selected: d.date == model.day,
                  onSelected:
                      model.savingChoice ? null : (_) => model.setDay(d.date),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text('Horario', style: type.caption),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final s in model.slots)
                ChoiceChip(
                  key: Key('revisit-slot-${s.timeSlotId}'),
                  label: Text(s.label),
                  selected: s.timeSlotId == model.timeSlotId,
                  onSelected: model.savingChoice
                      ? null
                      : (_) => model.setTimeSlot(s.timeSlotId),
                ),
            ],
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        body,
        const SizedBox(height: 12),
        SplgButton(
          key: const Key('revisit-save'),
          title: 'Confirmar día y horario',
          loading: model.savingChoice,
          onPressed: model.canSaveChoice ? model.saveChoice : null,
        ),
        const SizedBox(height: 8),
        SplgButton(
          key: const Key('revisit-cancel-choose'),
          title: 'Volver',
          style: SplgButtonStyle.outlined,
          onPressed: model.savingChoice ? null : model.cancelChoosing,
        ),
      ],
    );
  }
}
