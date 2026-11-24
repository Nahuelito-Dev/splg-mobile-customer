import 'dart:async';

import 'package:stacked/stacked.dart';

import 'package:splg_customer/app/app.locator.dart';
import 'package:splg_customer/domain/order_revisit.dart';
import 'package:splg_customer/services/order_revisit_service.dart';
import 'package:splg_customer/services/order_tracking_service.dart';

/// La nueva visita de un pedido que no se pudo entregar: se lee del back, se
/// vuelve a leer con cada aviso en vivo, y el cliente la acepta («Me sirve») o
/// elige otro día y horario entre los que el back ofrece. Un rechazo del back
/// se muestra tal cual; nada se da por hecho sin su respuesta.
class RevisitCardModel extends BaseViewModel {
  RevisitCardModel({
    required this.orderId,
    OrderRevisitService? service,
    Stream<void>? changes,
  })  : _serviceOverride = service,
        _changesOverride = changes;

  final String orderId;
  final OrderRevisitService? _serviceOverride;
  final Stream<void>? _changesOverride;
  StreamSubscription<void>? _sub;
  bool _disposed = false;

  OrderRevisitService get _service =>
      _serviceOverride ?? locator<OrderRevisitService>();

  /// La nueva visita, o null si el pedido no tiene (o todavía no se leyó).
  OrderRevisit? revisit;

  /// «Me sirve» en curso.
  bool accepting = false;

  /// Por qué no salió la última acción (texto del back).
  String? problem;

  /// Lo que se acaba de confirmar, para decírselo al cliente.
  String? notice;

  // --- Elegir otro día y horario ---
  bool choosing = false;
  bool loadingOptions = false;
  String? optionsError;
  List<RevisitDay> days = const [];
  String? day;
  String? timeSlotId;
  bool savingChoice = false;

  bool get visible => revisit?.exists ?? false;
  bool get canRespond => revisit?.canRespond ?? false;

  List<RevisitSlot> get slots {
    for (final d in days) {
      if (d.date == day) return d.slots;
    }
    return const [];
  }

  bool get noOptions =>
      choosing && !loadingOptions && optionsError == null && days.isEmpty;

  bool get canSaveChoice =>
      day != null && timeSlotId != null && !savingChoice && !loadingOptions;

  /// Título de la tarjeta según en qué está la nueva visita.
  String get title {
    final r = revisit;
    if (r == null) return '';
    if (r.awaitsDistributor) return 'No pudimos entregarte el pedido';
    return r.isConfirmed ? 'Nueva fecha de entrega' : 'No te encontramos';
  }

  /// Lo que se le dice al cliente, con el día y la franja que mandó el back.
  String get message {
    final r = revisit;
    if (r == null) return '';
    final when = r.when;
    if (r.awaitsDistributor || when == null) {
      return 'Pasamos y no pudimos entregártelo. La distribuidora se va a '
          'comunicar con vos para coordinar la entrega.';
    }
    if (r.isConfirmed) return 'Pasamos $when.';
    return 'Pasamos y no pudimos entregarte el pedido. Volvemos $when.';
  }

  Future<void> initialize() async {
    _sub = (_changesOverride ?? locator<OrderTrackingService>().revisitChanges)
        .listen((_) => unawaited(load()));
    await load();
  }

  /// Lee la nueva visita. Si falla la lectura queda lo que ya había: la
  /// tarjeta no inventa ni borra un estado.
  Future<void> load() async {
    final result = await _service.fetch(orderId);
    if (_disposed) return;
    if (result.ok && result.data != null) {
      revisit = result.data;
      notifyListeners();
    }
  }

  /// «Me sirve».
  Future<void> accept() async {
    if (accepting || !canRespond) return;
    accepting = true;
    problem = null;
    notice = null;
    notifyListeners();
    final result = await _service.accept(orderId);
    if (_disposed) return;
    accepting = false;
    _apply(result.ok ? result.data : null, result.message,
        done: '¡Listo! Quedó confirmada la nueva visita.');
  }

  /// «Elegir otro día y horario»: abre el selector y lee los días con lugar.
  Future<void> startChoosing() async {
    if (!canRespond) return;
    choosing = true;
    problem = null;
    notice = null;
    await loadOptions();
  }

  void cancelChoosing() {
    choosing = false;
    problem = null;
    notifyListeners();
  }

  Future<void> loadOptions() async {
    loadingOptions = true;
    optionsError = null;
    notifyListeners();
    final result = await _service.options(orderId);
    if (_disposed) return;
    loadingOptions = false;
    if (result.ok) {
      days = result.data ?? const [];
      // Por omisión, el día propuesto si sigue con lugar; si no, el primero.
      final proposed = revisit?.scheduledDate;
      day = days.any((d) => d.date == proposed)
          ? proposed
          : (days.isEmpty ? null : days.first.date);
      timeSlotId = slots.isEmpty ? null : slots.first.timeSlotId;
    } else {
      days = const [];
      day = null;
      timeSlotId = null;
      optionsError = result.message;
    }
    notifyListeners();
  }

  void setDay(String value) {
    if (value == day) return;
    day = value;
    timeSlotId = slots.isEmpty ? null : slots.first.timeSlotId;
    problem = null;
    notifyListeners();
  }

  void setTimeSlot(String value) {
    timeSlotId = value;
    problem = null;
    notifyListeners();
  }

  /// Guarda el día y la franja elegidos. Si el back los rechaza (se llenó la
  /// franja, por ejemplo) se muestra y se vuelven a leer los días con lugar.
  Future<void> saveChoice() async {
    final d = day, s = timeSlotId;
    if (d == null || s == null || savingChoice) return;
    savingChoice = true;
    problem = null;
    notifyListeners();
    final result = await _service.choose(orderId, date: d, timeSlotId: s);
    if (_disposed) return;
    savingChoice = false;
    if (result.ok && result.data != null) {
      choosing = false;
      _apply(result.data, null, done: '¡Listo! Cambiamos la visita.');
      return;
    }
    problem = result.message;
    notifyListeners();
    await loadOptions();
  }

  void _apply(OrderRevisit? next, String? failure, {required String done}) {
    if (next != null) {
      revisit = next;
      notice = done;
    } else {
      problem = failure;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    super.dispose();
  }
}
