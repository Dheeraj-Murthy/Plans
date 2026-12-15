import 'package:flutter_test/flutter_test.dart';
import 'package:plans_app/features/budget/helpers/transaction_time_label.dart';

void main() {
  final now = DateTime(2026, 12, 15, 16, 30);
  String l(DateTime d, {bool top = false}) =>
      transactionTimeLabel(when: d, isTopup: top, now: now);

  test('today / yesterday / older', () {
    expect(l(DateTime(2026, 12, 15, 10, 15)), 'Paid Today, 10:15 AM');
    expect(l(DateTime(2026, 12, 14, 12, 51)), 'Paid Yesterday, 12:51 PM');
    expect(l(DateTime(2026, 10, 3, 17, 49)), 'Paid on 03 Oct, 5:49 PM');
  });
  test('midnight, noon, topup, other year', () {
    expect(l(DateTime(2026, 12, 15, 0, 5)), 'Paid Today, 12:05 AM');
    expect(l(DateTime(2026, 12, 15, 12, 0), top: true), 'Added Today, 12:00 PM');
    expect(l(DateTime(2025, 1, 9, 9, 34)), 'Paid on 09 Jan 2025, 9:34 AM');
  });
}
