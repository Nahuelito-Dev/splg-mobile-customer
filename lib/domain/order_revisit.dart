/// La nueva visita de un pedido después de una entrega fallida
/// (`GET /api/v3/orders/:id/revisit`). El día, la franja y si se puede
/// contestar los decide el back: acá no se calcula nada.
class OrderRevisit {
  const OrderRevisit({
    required this.status,
    required this.failedVisitCount,
    this.scheduledDate,
    this.timeSlotId,
    this.timeSlotName,
    this.windowStart,
    this.windowEnd,
    this.canRespond = false,
  });

  /// `proposed` | `confirmed` | `awaiting_admin`; null si el pedido no tuvo
  /// visitas fallidas.
  final String? status;
  final int failedVisitCount;

  /// `AAAA-MM-DD`; null si decide la distribuidora y todavía no la fijó.
  final String? scheduledDate;
  final String? timeSlotId;
  final String? timeSlotName;
  final String? windowStart;
  final String? windowEnd;

  /// El cliente todavía puede aceptar la propuesta o elegir otro día.
  final bool canRespond;

  factory OrderRevisit.fromJson(Map<String, dynamic> j) => OrderRevisit(
        status: j['status']?.toString(),
        failedVisitCount: (j['failedVisitCount'] as num?)?.toInt() ?? 0,
        scheduledDate: j['scheduledDate']?.toString(),
        timeSlotId: j['timeSlotId']?.toString(),
        timeSlotName: j['timeSlotName']?.toString(),
        windowStart: j['windowStart']?.toString(),
        windowEnd: j['windowEnd']?.toString(),
        canRespond: j['canRespond'] == true,
      );

  /// Hay una nueva visita para mostrar.
  bool get exists => status != null;
  bool get isProposed => status == 'proposed';
  bool get isConfirmed => status == 'confirmed';
  bool get awaitsDistributor => status == 'awaiting_admin';

  /// «el jueves 26/11 entre las 09:00 y las 13:00»; sin franja, sólo el día;
  /// sin día, null.
  String? get when {
    final day = scheduledDate;
    if (day == null || day.isEmpty) return null;
    final from = windowStart, to = windowEnd;
    final base = 'el ${revisitDayLabel(day)}';
    if (from == null || to == null || from.isEmpty || to.isEmpty) return base;
    return '$base entre las ${revisitTime(from)} y las ${revisitTime(to)}';
  }
}

/// Una franja con lugar en un día (`GET /api/v3/orders/:id/revisit/options`).
class RevisitSlot {
  const RevisitSlot({
    required this.timeSlotId,
    required this.name,
    required this.startTime,
    required this.endTime,
    required this.remaining,
  });

  final String timeSlotId;
  final String name;
  final String startTime;
  final String endTime;
  final int remaining;

  factory RevisitSlot.fromJson(Map<String, dynamic> j) => RevisitSlot(
        timeSlotId: j['timeSlotId']?.toString() ?? '',
        name: j['name']?.toString() ?? '',
        startTime: j['startTime']?.toString() ?? '',
        endTime: j['endTime']?.toString() ?? '',
        remaining: (j['remaining'] as num?)?.toInt() ?? 0,
      );

  /// «Mañana · 09:00 a 13:00».
  String get label =>
      '$name · ${revisitTime(startTime)} a ${revisitTime(endTime)}';
}

/// Un día en que la distribuidora reparte, con sus franjas libres.
class RevisitDay {
  const RevisitDay({required this.date, required this.slots});

  /// `AAAA-MM-DD`.
  final String date;
  final List<RevisitSlot> slots;

  factory RevisitDay.fromJson(Map<String, dynamic> j) => RevisitDay(
        date: j['date']?.toString() ?? '',
        slots: [
          for (final s in (j['slots'] as List? ?? const []).whereType<Map>())
            RevisitSlot.fromJson(Map<String, dynamic>.from(s)),
        ],
      );

  /// «jueves 26/11».
  String get label => revisitDayLabel(date);
}

const _weekdays = [
  'lunes',
  'martes',
  'miércoles',
  'jueves',
  'viernes',
  'sábado',
  'domingo',
];

/// «jueves 26/11» de un `AAAA-MM-DD`; si no es una fecha, el texto tal cual.
String revisitDayLabel(String date) {
  final p = date.split('-');
  final y = p.length == 3 ? int.tryParse(p[0]) : null;
  final m = p.length == 3 ? int.tryParse(p[1]) : null;
  final d = p.length == 3 ? int.tryParse(p[2]) : null;
  if (y == null || m == null || d == null) return date;
  return '${_weekdays[DateTime.utc(y, m, d).weekday - 1]} ${p[2]}/${p[1]}';
}

/// «09:00» de un «09:00:00».
String revisitTime(String time) =>
    time.length >= 5 ? time.substring(0, 5) : time;
