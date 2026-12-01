import 'package:image/image.dart' as img;

/// Encodes already thresholded receipt rows as normal-size ESC/POS GS v 0.
/// Unlike ESC * bit-image strips, each block is one horizontal raster command.
class PackedRaster {
  static const int maxBlockHeight = 128;

  static List<int> encode(img.Image image) {
    final stride = (image.width + 7) ~/ 8;
    // Explicit normal size and left alignment; the input is full-width.
    final out = <int>[0x1d, 0x21, 0x00, 0x1b, 0x61, 0x00];
    for (var top = 0; top < image.height; top += maxBlockHeight) {
      final remaining = image.height - top;
      final height = remaining < maxBlockHeight ? remaining : maxBlockHeight;
      out.addAll([
        0x1d, 0x76, 0x30, 0x00,
        stride & 0xff, (stride >> 8) & 0xff,
        height & 0xff, (height >> 8) & 0xff,
      ]);
      for (var y = top; y < top + height; y++) {
        for (var byteX = 0; byteX < stride; byteX++) {
          var value = 0;
          for (var bit = 0; bit < 8; bit++) {
            final x = byteX * 8 + bit;
            if (x < image.width && image.getPixel(x, y).r < 128) {
              value |= 0x80 >> bit;
            }
          }
          out.add(value);
        }
      }
    }
    return out;
  }
}
