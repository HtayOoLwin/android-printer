import 'package:flutter_test/flutter_test.dart';
import 'package:android_printer/models/print_job.dart';
import 'package:android_printer/models/cashier_bill_job.dart';

void main() {
  test('ACK V2 preserves the original quantity snapshot', () {
    final item = PrintJobItem.fromJson({
      'row_name': 'row-1', 'qty': 3,
      'base_printed_qty': 2, 'target_printed_qty': 5,
    });
    expect(item.hasValidSnapshot, isTrue);
    expect(item.toAckJson(), {
      'row_name': 'row-1', 'qty': 3,
      'base_printed_qty': 2, 'target_printed_qty': 5,
    });
  });
  test('legacy or inconsistent snapshot is not valid', () {
    expect(PrintJobItem.fromJson({'row_name': 'r', 'qty': 3}).hasValidSnapshot, isFalse);
    expect(PrintJobItem.fromJson({
      'row_name': 'r', 'qty': 3,
      'base_printed_qty': 2, 'target_printed_qty': 6,
    }).hasValidSnapshot, isFalse);
  });
  test('cashier claim preserves attempt count', () {
    expect(CashierBillJob.fromJson({'attempt_count': 2}).attemptCount, 2);
  });
}
