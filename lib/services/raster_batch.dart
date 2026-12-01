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

  /// Use native font A only when every cell is printable ASCII and fits.
  /// Otherwise preserve the existing Unicode image rendering for the whole row.
  bool tryTextRow(
    List<String> cells,
    List<double> ratios, {
    required int paperWidth,
    List<PosAlign>? aligns,
    bool bold = false,
  }) {
    if (mode != PrinterRasterMode.hybrid) return false;
    final line = formatNativeRow(cells, ratios,
        columns: paperWidth == 58 ? 32 : 48, aligns: aligns);
    if (line == null) return false;
    flush();
    bytes.addAll(generator.text(line,
        styles: PosStyles(align: PosAlign.left, bold: bold, fontType: PosFontType.fontA)));
    return true;
  }

  static String? formatNativeRow(
    List<String> cells,
    List<double> ratios, {
    required int columns,
    List<PosAlign>? aligns,
  }) {
    if (cells.isEmpty || cells.length != ratios.length ||
        (aligns != null && aligns.length != cells.length)) {
      return null;
    }
    if (cells.any((cell) => cell.codeUnits.any((c) => c < 32 || c > 126))) return null;
    final parts = <String>[];
    var used = 0;
    for (var i = 0; i < cells.length; i++) {
      final width = i == cells.length - 1
          ? columns - used
          : (columns * ratios[i]).floor();
      final cell = cells[i];
      if (width < 0 || cell.length > width) return null;
      final gap = width - cell.length;
      final alignment = aligns?[i] ?? PosAlign.left;
      final left = alignment == PosAlign.right ? gap
          : alignment == PosAlign.center ? gap ~/ 2 : 0;
      parts.add(cell.padLeft(cell.length + left).padRight(width));
      used += width;
    }
    return parts.join();
  }

  void add(img.Image image, {PosAlign align = PosAlign.left}) {
    if (mode == PrinterRasterMode.standard) {
      bytes.addAll(generator.imageRaster(image, align: align));
      return;
    }
    if (mode == PrinterRasterMode.bitImage || mode == PrinterRasterMode.hybrid) {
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
