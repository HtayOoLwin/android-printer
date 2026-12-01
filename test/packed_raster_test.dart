import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:android_printer/services/packed_raster.dart';

void main() {
  test('stream preserves ink and replaces long blank runs with dot feeds', () {
    final first = img.Image(width: 8, height: 6);
    final second = img.Image(width: 8, height: 6);
    img.fill(first, color: img.ColorRgb8(255, 255, 255));
    img.fill(second, color: img.ColorRgb8(255, 255, 255));
    first.setPixelRgb(0, 0, 0, 0, 0);
    second.setPixelRgb(7, 5, 0, 0, 0);
    final data = <int>[];
    final stream = PackedRasterStream(8, data);
    stream.add(first);
    stream.add(second);
    stream.finish();
    expect(data, [
      0x1d, 0x21, 0, 0x1b, 0x61, 0,
      0x1d, 0x76, 0x30, 0, 1, 0, 1, 0, 0x80,
      0x1b, 0x4a, 10,
      0x1d, 0x76, 0x30, 0, 1, 0, 1, 0, 1,
    ]);
  });
  test('stream fills blocks across multiple image rows', () {
    final image = img.Image(width: 576, height: 40);
    img.fill(image, color: img.ColorRgb8(0, 0, 0));
    final data = <int>[];
    final stream = PackedRasterStream(576, data);
    stream.add(image);
    stream.add(image);
    stream.finish();
    expect(data.sublist(6, 14), [0x1d, 0x76, 0x30, 0, 72, 0, 56, 0]);
    final next = 14 + 72 * 56;
    expect(data.sublist(next, next + 8), [0x1d, 0x76, 0x30, 0, 72, 0, 24, 0]);
    expect(data.length, next + 8 + 72 * 24);
  });
  test('packs pixels MSB first and pads non-byte width with white', () {
    final image = img.Image(width: 9, height: 1);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    image.setPixelRgb(0, 0, 0, 0, 0);
    image.setPixelRgb(8, 0, 0, 0, 0);
    expect(PackedRaster.encode(image), [
      0x1d, 0x21, 0, 0x1b, 0x61, 0,
      0x1d, 0x76, 0x30, 0, 2, 0, 1, 0, 0x80, 0x80,
    ]);
  });
  test('wide receipts preserve every row across bounded raster blocks', () {
    final image = img.Image(width: 576, height: 180);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    for (var y = 0; y < image.height; y++) {
      image.setPixelRgb(y % 8, y, 0, 0, 0);
    }
    final encoded = PackedRaster.encode(image);
    expect(PackedRaster.blockHeightForWidth(576), 56);
    var offset = 6;
    var row = 0;
    while (offset < encoded.length) {
      expect(encoded.sublist(offset, offset + 4), [0x1d, 0x76, 0x30, 0]);
      final stride = encoded[offset + 4] + 256 * encoded[offset + 5];
      final height = encoded[offset + 6] + 256 * encoded[offset + 7];
      expect(stride, 72);
      expect(stride * height, lessThanOrEqualTo(4096));
      offset += 8;
      for (var y = 0; y < height; y++, row++) {
        expect(encoded[offset], 0x80 >> (row % 8));
        expect(encoded.sublist(offset + 1, offset + stride), everyElement(0));
        offset += stride;
      }
    }
    expect(row, 180);
  });
  test('splits long images without dropping or padding rows', () {
    final image = img.Image(width: 8, height: 129);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    image.setPixelRgb(7, 128, 0, 0, 0);
    final data = PackedRaster.encode(image);
    expect(data.sublist(6, 14), [0x1d, 0x76, 0x30, 0, 1, 0, 128, 0]);
    expect(data.sublist(14, 142), everyElement(0));
    expect(data.sublist(142), [0x1d, 0x76, 0x30, 0, 1, 0, 1, 0, 1]);
  });
}
