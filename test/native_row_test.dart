import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:android_printer/services/raster_batch.dart';

void main() {
  test('native row aligns amount without truncation', () {
    final row = RasterBatch.formatNativeRow(['Rice', '2,000'], [0.5, 0.5],
        columns: 32, aligns: [PosAlign.left, PosAlign.right]);
    expect(row, isNotNull);
    expect(row!.length, 32);
    expect(row.endsWith('2,000'), isTrue);
  });
  test('Myanmar and long text fall back to raster', () {
    expect(RasterBatch.formatNativeRow(['မြန်မာစာ'], [1], columns: 32), isNull);
    expect(RasterBatch.formatNativeRow(['long name', '100'], [0.25, 0.75],
        columns: 16), isNull);
  });
  test('control characters fall back to raster', () {
    expect(RasterBatch.formatNativeRow(['a\nb'], [1], columns: 32), isNull);
  });
}
