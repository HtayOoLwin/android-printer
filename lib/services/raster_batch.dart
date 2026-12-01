import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:image/image.dart' as img;

import '../models/printer_config.dart';

/// Groups adjacent full-width rows without changing their pixel dimensions.
/// Bound the batch size for printers with small raster buffers.
class RasterBatch {
  RasterBatch(this.generator, this.bytes, this.mode);

  final Generator generator;
  final List<int> bytes;
  final PrinterRasterMode mode;
  static const maxHeight = 256;
  final List<img.Image> _rows = [];
  int _height = 0;

  void add(img.Image image, {PosAlign align = PosAlign.left}) {
    if (mode == PrinterRasterMode.standard) {
      bytes.addAll(generator.imageRaster(image, align: align));
      return;
    }
    if (mode == PrinterRasterMode.bitImage) {
      bytes.addAll(generator.image(image, align: align));
      return;
    }
    if (mode == PrinterRasterMode.compatibility) {
      bytes.addAll(generator.imageRaster(
        image, align: align, imageFn: PosImageFn.graphics,
      ));
      return;
    }
    if (_rows.isNotEmpty &&
        (_rows.first.width != image.width || _height + image.height > maxHeight)) {
      flush();
    }
    if (image.height > maxHeight) {
      bytes.addAll(generator.imageRaster(image, align: align));
      return;
    }
    _rows.add(image);
    _height += image.height;
  }

  void flush() {
    if (_rows.isEmpty) return;
    if (_rows.length == 1) {
      bytes.addAll(generator.imageRaster(_rows.first, align: PosAlign.left));
    } else {
      final combined = img.Image(width: _rows.first.width, height: _height);
      var y = 0;
      for (final row in _rows) {
        img.compositeImage(combined, row, dstX: 0, dstY: y);
        y += row.height;
      }
      bytes.addAll(generator.imageRaster(combined, align: PosAlign.left));
    }
    _rows.clear();
    _height = 0;
  }
}
