
// ignore_for_file: unnecessary_brace_in_string_interps

import 'dart:ui' as ui;

import '../models/printer_config.dart';
import 'raster_batch.dart';
import 'packed_raster.dart';

import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart' as dom;
import 'package:image/image.dart' as img;

/// Render cashier receipts using native ASCII rows in Hybrid mode.
/// Supports Myanmar Unicode rendering.
///
/// Print darkness improvements:
/// 1. Stronger font weight.
/// 2. Pure black/white image conversion.
///
/// Raster item detail cells use 20 dots; other raster text uses 22 dots.
/// Hybrid native rows use the printer's normal fixed-size font A.
/// Emphasize headings and totals with weight, not size.
class CashierBillTicketBuilder {
  Future<List<int>> build({
    required String htmlContent,
    required int paperWidth,
    PrinterRasterMode rasterMode = PrinterRasterMode.standard,
  }) async {
    if (htmlContent.trim().isEmpty) {
      throw StateError('Cashier bill HTML is empty.');
    }

    final document = html_parser.parse(htmlContent);

    final receipt = document.querySelector('.receipt');

    // The Frappe API stamps a REPRINT banner outside .receipt.
    // This builder rasterizes selected receipt fields instead of drawing
    // the original DOM, so preserve the marker explicitly.
    final isReprint =
        document.querySelector('.cashier-reprint-banner') != null ||
        (document.body?.children.any(
              (element) =>
                  element.localName == 'div' &&
                  _text(element).toUpperCase() == 'REPRINT',
            ) ??
            false);

    if (receipt == null) {
      throw StateError(
        'Expected a .receipt element in cashier HTML.',
      );
    }

    final itemTable = receipt.querySelector('.item-table');
    final summaryTable = receipt.querySelector('.summary-table');

    if (itemTable == null || summaryTable == null) {
      throw StateError(
        'Cashier HTML is missing item or summary table.',
      );
    }

    final profile = await CapabilityProfile.load();

    final generator = Generator(
      paperWidth == 58
          ? PaperSize.mm58
          : PaperSize.mm80,
      profile,
    );

    final width = paperWidth == 58 ? 384 : 576;

    // Reset retained printer state at the start of every receipt.
    final bytes = <int>[0x1b, 0x40, 0x1d, 0x21, 0x00];
    // Keep native ASCII in Hybrid mode; send only fallback rows as
    // packed GS v 0 images rather than ESC * 24-dot strips.
    final raster = RasterBatch(generator, bytes, rasterMode);
    const receiptFontSize = 22.0;
    const itemNameFontSize = 20.0;
    final itemBlockHeight = PackedRaster.blockHeightForWidth(width);
    final itemImages = <img.Image>[];
    var itemImageHeight = 0;

    void flushItemImages() {
      if (itemImages.isEmpty) return;
      final combined = img.Image(width: width, height: itemImageHeight);
      img.fill(combined, color: img.ColorRgb8(255, 255, 255));
      var y = 0;
      for (final image in itemImages) {
        img.compositeImage(combined, image, dstY: y);
        y += image.height;
      }
      bytes.addAll(PackedRaster.encode(combined));
      itemImages.clear();
      itemImageHeight = 0;
    }
    // Cashier receipts are rasterized, not rendered by a CSS engine.
    const itemRatios = <double>[0.20, 0.55, 0.25];

    // ========================================================
    // Add a raster text row
    // ========================================================

    Future<void> addRow(
      List<String> cells,
      List<double> ratios, {
      List<ui.TextAlign>? aligns,
      bool bold = false,
      double bottomGap = 3,
      double minRowHeight = 0,
      List<double>? cellFontSizes,
      bool itemDetail = false,
    }) async {
      final nativeAligns = aligns?.map((align) {
        if (align == ui.TextAlign.right || align == ui.TextAlign.end) {
          return PosAlign.right;
        }
        if (align == ui.TextAlign.center) return PosAlign.center;
        return PosAlign.left;
      }).toList();
      if (!itemDetail && raster.tryTextRow(cells, ratios, paperWidth: paperWidth,
          aligns: nativeAligns, bold: bold)) {
        return;
      }
      final image = await _rasterRow(
        cells: cells,
        ratios: ratios,
        width: width,
        aligns: aligns,
        bold: bold,
        fontSize: receiptFontSize,
        cellFontSizes: cellFontSizes,
        bottomGap: bottomGap,
        minRowHeight: minRowHeight,
        consistentItemFont: itemDetail,
      );

      if (rasterMode == PrinterRasterMode.hybrid) {
        raster.flush();
        if (itemDetail) {
          if (itemImageHeight + image.height > itemBlockHeight) {
            flushItemImages();
          }
          if (image.height > itemBlockHeight) {
            bytes.addAll(PackedRaster.encode(image));
          } else {
            itemImages.add(image);
            itemImageHeight += image.height;
          }
        } else {
          bytes.addAll(PackedRaster.encode(image));
        }
      } else {
        raster.add(image);
      }
    }

    // ========================================================
    // Dashed horizontal line
    // ========================================================

    Future<void> addRule() async {
      if (rasterMode == PrinterRasterMode.hybrid) {
        raster.flush();
        bytes.addAll([0x1d, 0x21, 0x00]);
        bytes.addAll(generator.hr(ch: '-'));
        return;
      }
      final picture = ui.PictureRecorder();

      final canvas = ui.Canvas(picture);

      canvas.drawColor(
        const ui.Color(0xFFFFFFFF),
        ui.BlendMode.src,
      );

      final pen = ui.Paint()
        ..color = const ui.Color(0xFF000000)
        ..strokeWidth = 1;

      for (var x = 0.0; x < width.toDouble(); x += 14) {
        canvas.drawLine(
          ui.Offset(x, 8),
          ui.Offset(x + 8, 8),
          pen,
        );
      }

      final bitmap = await picture
          .endRecording()
          .toImage(width, 16);

      raster.add(await _convert(bitmap), align: PosAlign.center);
    }

    // ========================================================
    // Reprint label (not present on normal cashier receipts)
    // ========================================================

    if (isReprint) {
      await addRule();
      await addRow(
        ['REPRINT'],
        [1],
        aligns: [ui.TextAlign.center],
        bold: true,
        bottomGap: 7,
      );
      await addRule();
    }

    // ========================================================
    // Company Name
    // ========================================================

    final company = _text(
      receipt.querySelector('.company-name'),
    );

    if (company.isNotEmpty) {
      await addRow(
        [company],
        [1],
        aligns: [ui.TextAlign.center],
        bold: true,
        bottomGap: 6,
      );
    }

    // Company phone and description come from ERPNext receipt HTML.
    // Render these explicitly because the cashier builder uses raster rows
    // and does not apply the supplied HTML/CSS automatically.
    final companyPhone = _text(receipt.querySelector('.company-phone'));
    final companyDescription =
        _text(receipt.querySelector('.company-description'));

    if (companyPhone.isNotEmpty) {
      await addRow(
        [companyPhone],
        [1],
        aligns: [ui.TextAlign.center],
        bottomGap: 2,
      );
    }

    await addRule();

    // ========================================================
    // Invoice Information
    // ========================================================

    final infoRows = receipt.querySelectorAll(
      '.info-table tr',
    );

    for (final row in infoRows) {
      final cells = row.querySelectorAll('td');
      if (cells.isEmpty) continue;

      if (cells.length == 1) {
        await addRow(
          [_text(cells.first)],
          [1],
          aligns: [ui.TextAlign.center],
          bold: true,
        );
        continue;
      }

      final leftText = _text(cells.first);
      final rightCell = cells.last;
      final checkLabel = _text(rightCell.querySelector('.check-label'));
      final checkDate = _text(rightCell.querySelector('.check-date'));

      if (checkLabel.isNotEmpty || checkDate.isNotEmpty) {
        final checkText = [
          checkLabel,
          checkDate,
        ].where((value) => value.isNotEmpty).join(' ');

        // Check whether both sides fit at their intended font size.
        // Keep a little breathing room between the invoice/table and time.
        final leftWidth = _measureTextWidth(leftText, receiptFontSize);
        final rightWidth = _measureTextWidth(checkText, receiptFontSize);
        final availableWidth = width.toDouble() - 16;
        const columnGap = 12.0;

        if (leftWidth + rightWidth + columnGap <= availableWidth) {
          // A single line fits: no forced date/time line break.
          final leftRatio = (leftWidth + columnGap) / availableWidth;
          await addRow(
            [leftText, checkText],
            [leftRatio, 1 - leftRatio],
            aligns: [ui.TextAlign.left, ui.TextAlign.right],
            bottomGap: 3,
          );
        } else {
          // Not enough room: label stays beside invoice/table,
          // date and time move to the following line.
          await addRow(
            [leftText, checkLabel],
            [0.50, 0.50],
            aligns: [ui.TextAlign.left, ui.TextAlign.right],
            bold: true,
            bottomGap: 0,
          );
          if (checkDate.isNotEmpty) {
            await addRow(
              ['', checkDate],
              [0.50, 0.50],
              aligns: [ui.TextAlign.left, ui.TextAlign.right],
              bottomGap: 3,
            );
          }
        }
      } else {
        // Preserve support for the previous, flat invoice HTML.
        await addRow(
          [leftText, cells.skip(1).map(_text).join('  ')],
          [0.60, 0.40],
          aligns: [ui.TextAlign.left, ui.TextAlign.right],
        );
      }
    }

    await addRule();

    // ========================================================
    // Item Table Header
    // ========================================================

    await addRow(
      ['Qty', 'Item', 'Amount'],
      itemRatios,
      aligns: [
        ui.TextAlign.left,
        ui.TextAlign.left,
        ui.TextAlign.right,
      ],
      bold: true,
    );

    await addRule();

    // ========================================================
    // Item Details
    // ========================================================

    for (final tr in itemTable.querySelectorAll(
      'tbody tr',
    )) {
      final cells = tr.querySelectorAll('td');

      if (cells.length < 3) continue;

      await addRow(
        [
          _text(cells[0]),
          _text(cells[1]),
          _text(cells[2]),
        ],
        itemRatios,
        aligns: [
          ui.TextAlign.left,
          ui.TextAlign.left,
          ui.TextAlign.right,
        ],
        bottomGap: 1,
        // All item rows use the same renderer, regardless of language.
        // Compact spacing reduces paper feed and raster data.
        minRowHeight: 28,
        itemDetail: true,
        cellFontSizes: const [itemNameFontSize, itemNameFontSize, itemNameFontSize],
      );
    }

    flushItemImages();
    await addRule();

    // ========================================================
    // Summary
    // Subtotal / Commercial Tax / Service Charges / Net Total
    // ========================================================

    for (final tr in summaryTable.querySelectorAll('tr')) {
      final cells = tr.querySelectorAll('td');

      if (cells.isEmpty) continue;

      final isNetTotal = tr.classes.contains('net-total-row');
      final summaryText = cells.map(_text).join(' ').toLowerCase();
      final isChargeRow = summaryText.contains('commercial tax') ||
          summaryText.contains('service charge');
      // Give tax/service labels more room so the percentage stays
      // beside the label, not on a second line.
      final threeColumnRatios = isChargeRow
          ? <double>[0.08, 0.67, 0.25]
          : <double>[0.34, 0.39, 0.27];

      if (cells.length >= 3) {
        await addRow(
          [
            _text(cells[0]),
            _text(cells[1]),
            _text(cells[2]),
          ],
          threeColumnRatios,
          aligns: [
            ui.TextAlign.left,
            ui.TextAlign.right,
            ui.TextAlign.right,
          ],
          bold: isNetTotal,
        );
      } else if (cells.length == 2) {
        await addRow(
          [
            _text(cells[0]),
            _text(cells[1]),
          ],
          isChargeRow ? [0.78, 0.22] : [0.7, 0.3],
          aligns: [
            ui.TextAlign.right,
            ui.TextAlign.right,
          ],
          bold: isNetTotal,
        );
      }
    }

    await addRule();

    // Print company description as the footer, below the final rule.
    if (companyDescription.isNotEmpty) {
      await addRow(
        [companyDescription],
        [1],
        aligns: [ui.TextAlign.center],
        bottomGap: 4,
      );
    }

    // ========================================================
    // Feed and Cut
    // ========================================================

    raster.flush();
    bytes.addAll(generator.feed(2));
    bytes.addAll(generator.cut());

    return bytes;
  }

  // ==========================================================
  // Clean HTML Text
  // ==========================================================

  static String _text(dom.Element? element) {
    if (element == null) return '';

    return element.text
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  // Measure single-line width before choosing the check-in/out layout.
  static double _measureTextWidth(String value, double fontSize) {
    if (value.isEmpty) return 0;
    final paragraph = (ui.ParagraphBuilder(
      ui.ParagraphStyle(maxLines: 1),
    )
          ..pushStyle(ui.TextStyle(
            fontSize: fontSize,
            fontWeight: ui.FontWeight.w600,
          ))
          ..addText(value))
        .build();
    paragraph.layout(const ui.ParagraphConstraints(width: 2000));
    return paragraph.longestLine;
  }

  // ==========================================================
  // Raster Text Renderer
  // ==========================================================

  Future<img.Image> _rasterRow({
    required List<String> cells,
    required List<double> ratios,
    required int width,
    List<ui.TextAlign>? aligns,
    required bool bold,
    required double fontSize,
    List<double>? cellFontSizes,
    required double bottomGap,
    required double minRowHeight,
    required bool consistentItemFont,
  }) async {
    const horizontalPadding = 4.0;

    final usableWidth = width - horizontalPadding * 2;

    final paragraphs = <ui.Paragraph>[];
    final columnWidths = <double>[];

    var totalHeight = 0.0;
    var commonBaseline = 0.0;
    var maxBelowBaseline = 0.0;

    for (var i = 0; i < cells.length; i++) {
      final columnWidth = usableWidth * ratios[i];

      columnWidths.add(columnWidth);


      final paragraph = (
        ui.ParagraphBuilder(
          ui.ParagraphStyle(
            textAlign: aligns != null && i < aligns.length
                ? aligns[i]
                : ui.TextAlign.left,
          ),
        )
          ..pushStyle(
            ui.TextStyle(
              fontSize: cellFontSizes?[i] ?? fontSize,
              // Use the same explicit Latin family and Myanmar fallbacks
              // on every item row, including mixed-language names.
              fontFamily: consistentItemFont ? 'Arial' : null,
              fontFamilyFallback: consistentItemFont
                  ? const ['Myanmar Text', 'Noto Sans Myanmar', 'Noto Sans']
                  : null,
              color: const ui.Color(0xFF000000),

              // Increase font weight without
              // increasing the font size.
              fontWeight: bold
                  ? ui.FontWeight.w900
                  : ui.FontWeight.w600,
            ),
          )
          ..addText(cells[i])
      ).build();

      paragraph.layout(
        ui.ParagraphConstraints(
          width: columnWidth > 4
              ? columnWidth - 4
              : columnWidth,
        ),
      );

      paragraphs.add(paragraph);
      if (consistentItemFont) {
        final baseline = paragraph.alphabeticBaseline;
        if (baseline > commonBaseline) commonBaseline = baseline;
        final below = paragraph.height - baseline;
        if (below > maxBelowBaseline) maxBelowBaseline = below;
      }

      if (paragraph.height > totalHeight) {
        totalHeight = paragraph.height;
      }
    }

    if (consistentItemFont) {
      totalHeight = commonBaseline + maxBelowBaseline;
    }
    final rawHeight = (totalHeight + bottomGap + 8).ceil();

    // Avoid uneven spacing caused by mixed Myanmar/Latin font metrics.
    // Keep wrapped text fully visible rather than clipping it.
    final balancedHeight = rawHeight < minRowHeight
        ? minRowHeight.ceil()
        : rawHeight;

    // Never silently clip a long wrapped item name.
    final int height = balancedHeight < 20 ? 20 : balancedHeight;

    final recorder = ui.PictureRecorder();

    final canvas = ui.Canvas(recorder);

    canvas.drawColor(
      const ui.Color(0xFFFFFFFF),
      ui.BlendMode.src,
    );

    var x = horizontalPadding;

    for (var i = 0; i < paragraphs.length; i++) {
      canvas.drawParagraph(
        paragraphs[i],
        ui.Offset(x, consistentItemFont
            ? 4 + commonBaseline - paragraphs[i].alphabeticBaseline
            : 4),
      );

      x += columnWidths[i];
    }

    final bitmap = await recorder
        .endRecording()
        .toImage(width, height);

    return _convert(bitmap);
  }

  // ==========================================================
  // Image Conversion
  // ==========================================================

  Future<img.Image> _convert(ui.Image bitmap) async {
    final pixelWidth = bitmap.width;
    final pixelHeight = bitmap.height;
    final rgba = await bitmap.toByteData(format: ui.ImageByteFormat.rawRgba);
    bitmap.dispose();
    if (rgba == null) {
      throw StateError('Unable to rasterize cashier receipt.');
    }
    // Avoid PNG compression and decompression for every row.
    final decoded = img.Image.fromBytes(
      width: pixelWidth,
      height: pixelHeight,
      bytes: rgba.buffer,
      bytesOffset: rgba.offsetInBytes,
      order: img.ChannelOrder.rgba,
      numChannels: 4,
    );

    // Higher values make more gray pixels black.
    const int blackThreshold = 205;

    for (final pixel in decoded) {
      final r = pixel.r.toInt();
      final g = pixel.g.toInt();
      final b = pixel.b.toInt();

      final gray = (
        0.299 * r +
        0.587 * g +
        0.114 * b
      ).round();

      final color = gray < blackThreshold
          ? 0
          : 255;

      pixel
        ..r = color
        ..g = color
        ..b = color;
    }

    return decoded;
  }
}
