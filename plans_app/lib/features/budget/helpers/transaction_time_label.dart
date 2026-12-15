/// Paytm-style subtitle: "Paid Today, 10:15 AM", "Paid Yesterday, 12:51 PM",
/// "Paid on 03 Oct, 05:49 PM" (adds the year when it isn't the current one).
String transactionTimeLabel({
  required DateTime when,
  required bool isTopup,
  DateTime? now,
}) {
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(when.year, when.month, when.day);
  final diff = today.difference(day).inDays;

  final h = when.hour % 12 == 0 ? 12 : when.hour % 12;
  final mm = when.minute.toString().padLeft(2, '0');
  final time = '$h:$mm ${when.hour >= 12 ? 'PM' : 'AM'}';

  final verb = isTopup ? 'Added' : 'Paid';
  if (diff == 0) return '$verb Today, $time';
  if (diff == 1) return '$verb Yesterday, $time';
  final dd = when.day.toString().padLeft(2, '0');
  final year = when.year == n.year ? '' : ' ${when.year}';
  return '$verb on $dd ${months[when.month - 1]}$year, $time';
}
