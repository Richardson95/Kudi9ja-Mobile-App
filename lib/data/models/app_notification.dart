enum NotifyKind {
  repaymentDue,
  repaymentPaid,
  security,
  general,

  /// The Kudi9ja team answered a question or a complaint.
  support,
}

/// Reads a cached kind. Cached by name now; older builds cached the position
/// in a longer list, which is translated here. Kinds that no longer exist read
/// as [NotifyKind.general].
NotifyKind _cachedNotifyKind(Object? v) {
  if (v is String) {
    return NotifyKind.values.firstWhere((k) => k.name == v, orElse: () => NotifyKind.general);
  }
  const older = {2: NotifyKind.repaymentDue, 3: NotifyKind.repaymentPaid, 6: NotifyKind.security, 7: NotifyKind.general, 8: NotifyKind.support};
  return older[v] ?? NotifyKind.general;
}

/// An entry in the in-app notification centre.
class AppNotification {
  AppNotification({
    required this.id,
    required this.kind,
    required this.title,
    required this.body,
    required this.date,
    this.read = false,
    this.amount,
  });

  final String id;
  final NotifyKind kind;
  final String title;
  final String body;
  final DateTime date;
  final bool read;
  final double? amount;

  AppNotification copyWith({bool? read}) => AppNotification(
    id: id,
    kind: kind,
    title: title,
    body: body,
    date: date,
    read: read ?? this.read,
    amount: amount,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    'body': body,
    'date': date.toIso8601String(),
    'read': read,
    'amount': amount,
  };

  factory AppNotification.fromJson(Map<String, dynamic> j) => AppNotification(
    id: j['id'] as String,
    kind: _cachedNotifyKind(j['kind']),
    title: j['title'] as String,
    body: j['body'] as String,
    date: DateTime.parse(j['date'] as String),
    read: j['read'] as bool? ?? false,
    amount: (j['amount'] as num?)?.toDouble(),
  );
}
