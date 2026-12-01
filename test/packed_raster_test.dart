import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:android_printer/services/packed_raster.dart';

void main() {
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
