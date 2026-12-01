import 'package:image/image.dart' as img;

/// Encodes already thresholded receipt rows as normal-size ESC/POS GS v 0.
/// Unlike ESC * bit-image strips, each block is one horizontal raster command.
class PackedRaster {
  static const int maxBlockHeight = 128;
  // Keep wide printer raster payloads below 4 KiB per command.
  static const int maxBlockBytes = 4096;

  static int blockHeightForWidth(int width) {
    final stride = (width + 7) ~/ 8;
    if (stride <= 0) throw ArgumentError.value(width, 'width');
    final byBytes = maxBlockBytes ~/ stride;
    if (byBytes < 1) return 1;
    return byBytes < maxBlockHeight ? byBytes : maxBlockHeight;
  }

  static List<int> encode(img.Image image) {
    final stride = (image.width + 7) ~/ 8;
    // Explicit normal size and left alignment; the input is full-width.
    final out = <int>[0x1d, 0x21, 0x00, 0x1b, 0x61, 0x00];
    final blockHeight = blockHeightForWidth(image.width);
    for (var top = 0; top < image.height; top += blockHeight) {
      final remaining = image.height - top;
      final height = remaining < blockHeight ? remaining : blockHeight;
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

/// Streams item rows across raster block boundaries without resampling.
/// White-only runs use ESC J dot feeds instead of sending white raster pixels.
/// The printed vertical distance is preserved on ESC/POS-compatible printers.
class PackedRasterStream {
  PackedRasterStream(this.width, this.output)
      : stride = (width + 7) ~/ 8,
        blockHeight = PackedRaster.blockHeightForWidth(width);

  final int width;
  final List<int> output;
  final int stride;
  final int blockHeight;
  final List<int> _block = [];
  int _blankRows = 0;
  bool _started = false;
  static const int minFeedRows = 8;

  void add(img.Image image) {
    if (image.width != width) {
      throw ArgumentError('Raster row width changed');
    }
    if (!_started) {
      output.addAll([0x1d, 0x21, 0, 0x1b, 0x61, 0]);
      _started = true;
    }
    for (var y = 0; y < image.height; y++) {
      final row = List<int>.filled(stride, 0);
      var hasInk = false;
      for (var x = 0; x < width; x++) {
        if (image.getPixel(x, y).r < 128) {
          row[x ~/ 8] |= 0x80 >> (x % 8);
          hasInk = true;
        }
      }
      if (!hasInk) {
        _blankRows++;
      } else {
        _flushBlankRows();
        _appendRow(row);
      }
    }
  }

  void _appendRow(List<int> row) {
    _block.addAll(row);
    if (_block.length >= stride * blockHeight) _flushBlock();
  }

  void _flushBlock() {
    if (_block.isEmpty) return;
    final height = _block.length ~/ stride;
    output.addAll([
      0x1d, 0x76, 0x30, 0,
      stride & 0xff, (stride >> 8) & 0xff,
      height & 0xff, (height >> 8) & 0xff,
    ]);
    output.addAll(_block);
    _block.clear();
  }

  void _flushBlankRows() {
    if (_blankRows >= minFeedRows) {
      _flushBlock();
      while (_blankRows > 0) {
        final count = _blankRows > 255 ? 255 : _blankRows;
        output.addAll([0x1b, 0x4a, count]);
        _blankRows -= count;
      }
    } else {
      while (_blankRows > 0) {
        _appendRow(List<int>.filled(stride, 0));
        _blankRows--;
      }
    }
  }

  void finish() {
    _flushBlankRows();
    _flushBlock();
  }
}
