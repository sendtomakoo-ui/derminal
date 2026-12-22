import 'dart:ui' hide TextStyle;
import 'package:flutter/painting.dart';

import 'package:xterm/src/ui/palette_builder.dart';
import 'package:xterm/src/ui/paragraph_cache.dart';
import 'package:xterm/xterm.dart';

/// Encapsulates the logic for painting various terminal elements.
class TerminalPainter {
  TerminalPainter({
    required TerminalTheme theme,
    required TerminalStyle textStyle,
    required TextScaler textScaler,
  })  : _textStyle = textStyle,
        _theme = theme,
        _textScaler = textScaler;

  /// A lookup table from terminal colors to Flutter colors.
  late var _colorPalette = PaletteBuilder(_theme).build();

  /// Size of each character in the terminal.
  late var _cellSize = _measureCharSize();

  /// The cached for cells in the terminal. Should be cleared when the same
  /// cell no longer produces the same visual output. For example, when
  /// [_textStyle] is changed, or when the system font changes.
  final _paragraphCache = ParagraphCache<int>(10240);
  final _runCache = ParagraphCache<(String, int, int)>(2048);

  TerminalStyle get textStyle => _textStyle;
  TerminalStyle _textStyle;
  set textStyle(TerminalStyle value) {
    if (value == _textStyle) return;
    _textStyle = value;
    _cellSize = _measureCharSize();
    _clearParagraphs();
  }

  TextScaler get textScaler => _textScaler;
  TextScaler _textScaler = TextScaler.linear(1.0);
  set textScaler(TextScaler value) {
    if (value == _textScaler) return;
    _textScaler = value;
    _cellSize = _measureCharSize();
    _clearParagraphs();
  }

  TerminalTheme get theme => _theme;
  TerminalTheme _theme;
  set theme(TerminalTheme value) {
    if (value == _theme) return;
    _theme = value;
    _colorPalette = PaletteBuilder(value).build();
    _clearParagraphs();
  }

  Size _measureCharSize() {
    const test = 'mmmmmmmmmm';

    final textStyle = _textStyle.toTextStyle();
    final builder = ParagraphBuilder(textStyle.getParagraphStyle());
    builder.pushStyle(
      textStyle.getTextStyle(textScaler: _textScaler),
    );
    builder.addText(test);

    final paragraph = builder.build();
    paragraph.layout(ParagraphConstraints(width: double.infinity));

    final result = Size(
      paragraph.maxIntrinsicWidth / test.length,
      paragraph.height,
    );

    paragraph.dispose();
    return result;
  }

  /// The size of each character in the terminal.
  Size get cellSize => _cellSize;

  /// When the set of font available to the system changes, call this method to
  /// clear cached state related to font rendering.
  void clearFontCache() {
    _cellSize = _measureCharSize();
    _clearParagraphs();
  }

  /// Paints the cursor based on the current cursor type.
  void paintCursor(
    Canvas canvas,
    Offset offset, {
    required TerminalCursorType cursorType,
    bool hasFocus = true,
  }) {
    final paint = Paint()
      ..color = _theme.cursor
      ..strokeWidth = 1;

    if (!hasFocus) {
      paint.style = PaintingStyle.stroke;
      canvas.drawRect(offset & _cellSize, paint);
      return;
    }

    switch (cursorType) {
      case TerminalCursorType.block:
        paint.style = PaintingStyle.fill;
        canvas.drawRect(offset & _cellSize, paint);
        return;
      case TerminalCursorType.underline:
        return canvas.drawLine(
          Offset(offset.dx, _cellSize.height - 1),
          Offset(offset.dx + _cellSize.width, _cellSize.height - 1),
          paint,
        );
      case TerminalCursorType.verticalBar:
        return canvas.drawLine(
          Offset(offset.dx, 0),
          Offset(offset.dx, _cellSize.height),
          paint,
        );
    }
  }

  @pragma('vm:prefer-inline')
  void paintHighlight(Canvas canvas, Offset offset, int length, Color color) {
    final endOffset =
        offset.translate(length * _cellSize.width, _cellSize.height);

    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;

    canvas.drawRect(
      Rect.fromPoints(offset, endOffset),
      paint,
    );
  }

  void _clearParagraphs() {
    _paragraphCache.clear();
    _runCache.clear();
  }

  void dispose() => _clearParagraphs();

  // Check every glyph, not just the total width: a fallback font could
  // compensate a narrow glyph with a wider one later in the string.
  bool _fitsGrid(Paragraph paragraph, int length) {
    final width = _cellSize.width;
    if ((paragraph.maxIntrinsicWidth - length * width).abs() > .01) {
      return false;
    }
    for (var i = 0; i < length; i++) {
      final glyph = paragraph.getGlyphInfoAt(i);
      if (glyph == null ||
          glyph.graphemeClusterCodeUnitRange.start != i ||
          glyph.graphemeClusterCodeUnitRange.end != i + 1 ||
          (glyph.graphemeClusterLayoutBounds.left - i * width).abs() > .01 ||
          (glyph.graphemeClusterLayoutBounds.width - width).abs() > .01) {
        return false;
      }
    }
    return true;
  }

  Paragraph? _layoutRun(String text, CellData cell) {
    final style = _foregroundStyle(cell).copyWith(
      fontFeatures: const [
        FontFeature.disable('liga'),
        FontFeature.disable('clig'),
        FontFeature.disable('calt'),
        FontFeature.disable('kern'),
      ],
    );
    final paragraph = ParagraphCache.layout(text, style, _textScaler);
    if (_fitsGrid(paragraph, text.length)) return paragraph;
    paragraph.dispose();
    return null;
  }

  // Keep background/glyph order, underlined spaces, and wide or fallback
  // glyphs on the original path. Each new run starts on its own grid column.
  int _runEnd(BufferLine line, int start, CellData cell) {
    if (cell.flags & (CellFlags.inverse | CellFlags.underline) != 0 ||
        cell.background != 0) {
      return start;
    }
    var end = start;
    while (end < line.length &&
        line.getWidth(end) == 1 &&
        line.getCodePoint(end) >= 0x20 &&
        line.getCodePoint(end) <= 0x7e &&
        line.getForeground(end) == cell.foreground &&
        line.getAttributes(end) == cell.flags &&
        line.getBackground(end) == 0) {
      end++;
    }
    return end;
  }

  /// Paints [line] to [canvas] at [offset]. The x offset of [offset] is usually
  /// 0, and the y offset is the top of the line.
  void paintLine(
    Canvas canvas,
    Offset offset,
    BufferLine line,
  ) {
    final cell = CellData.empty();
    final width = _cellSize.width;
    for (var i = 0; i < line.length;) {
      line.getCellData(i, cell);
      final end = _runEnd(line, i, cell);
      if (end == i) {
        paintCell(canvas, offset.translate(i * width, 0), cell);
        i += line.getWidth(i) == 2 ? 2 : 1;
        continue;
      }

      // Exclude padding before checking intrinsic width. These spaces have
      // no underline or background, so skipping them cannot erase any ink.
      var inkEnd = end;
      while (inkEnd > i && line.getCodePoint(inkEnd - 1) == 0x20) {
        inkEnd--;
      }
      if (inkEnd - i > 1) {
        final chars = StringBuffer();
        for (var j = i; j < inkEnd; j++) {
          chars.writeCharCode(line.getCodePoint(j));
        }
        final text = chars.toString();
        final paragraph = _runCache.get(
          (text, cell.foreground, cell.flags),
          () => _layoutRun(text, cell),
        );
        if (paragraph != null) {
          canvas.drawParagraph(paragraph, offset.translate(i * width, 0));
          i = end;
          continue;
        }
      }
      for (var j = i; j < inkEnd; j++) {
        line.getCellData(j, cell);
        paintCell(canvas, offset.translate(j * width, 0), cell);
      }
      i = end;
    }
  }

  @pragma('vm:prefer-inline')
  void paintCell(Canvas canvas, Offset offset, CellData cellData) {
    paintCellBackground(canvas, offset, cellData);
    paintCellForeground(canvas, offset, cellData);
  }

  /// Paints the character in the cell represented by [cellData] to [canvas] at
  /// [offset].
  @pragma('vm:prefer-inline')
  void paintCellForeground(Canvas canvas, Offset offset, CellData cellData) {
    final charCode = cellData.content & CellContent.codepointMask;
    if (charCode == 0) return;

    final cacheKey = cellData.getHash() ^ _textScaler.hashCode;
    final paragraph = _paragraphCache.get(cacheKey, () {
      final cellFlags = cellData.flags;

      // Flutter does not draw an underline below a space which is not between
      // other regular characters. As only single characters are drawn, this
      // will never produce an underline below a space in the terminal. As a
      // workaround the regular space CodePoint 0x20 is replaced with
      // the CodePoint 0xA0. This is a non breaking space and a underline can be
      // drawn below it.
      var char = String.fromCharCode(charCode);
      if (cellFlags & CellFlags.underline != 0 && charCode == 0x20) {
        char = String.fromCharCode(0xA0);
      }

      return ParagraphCache.layout(
          char, _foregroundStyle(cellData), _textScaler);
    });
    canvas.drawParagraph(paragraph!, offset);
  }

  TextStyle _foregroundStyle(CellData cell) {
    final flags = cell.flags;
    var color = flags & CellFlags.inverse == 0
        ? resolveForegroundColor(cell.foreground)
        : resolveBackgroundColor(cell.background);
    if (flags & CellFlags.faint != 0) color = color.withAlpha(128);
    return _textStyle.toTextStyle(
      color: color,
      bold: flags & CellFlags.bold != 0,
      italic: flags & CellFlags.italic != 0,
      underline: flags & CellFlags.underline != 0,
    );
  }

  /// Paints the background of a cell represented by [cellData] to [canvas] at
  /// [offset].
  @pragma('vm:prefer-inline')
  void paintCellBackground(Canvas canvas, Offset offset, CellData cellData) {
    late Color color;
    final colorType = cellData.background & CellColor.typeMask;

    if (cellData.flags & CellFlags.inverse != 0) {
      color = resolveForegroundColor(cellData.foreground);
    } else if (colorType == CellColor.normal) {
      return;
    } else {
      color = resolveBackgroundColor(cellData.background);
    }

    final paint = Paint()..color = color;
    final doubleWidth = cellData.content >> CellContent.widthShift == 2;
    final widthScale = doubleWidth ? 2 : 1;
    final size = Size(_cellSize.width * widthScale + 1, _cellSize.height);
    canvas.drawRect(offset & size, paint);
  }

  /// Get the effective foreground color for a cell from information encoded in
  /// [cellColor].
  @pragma('vm:prefer-inline')
  Color resolveForegroundColor(int cellColor) {
    final colorType = cellColor & CellColor.typeMask;
    final colorValue = cellColor & CellColor.valueMask;

    switch (colorType) {
      case CellColor.normal:
        return _theme.foreground;
      case CellColor.named:
      case CellColor.palette:
        return _colorPalette[colorValue];
      case CellColor.rgb:
      default:
        return Color(colorValue | 0xFF000000);
    }
  }

  /// Get the effective background color for a cell from information encoded in
  /// [cellColor].
  @pragma('vm:prefer-inline')
  Color resolveBackgroundColor(int cellColor) {
    final colorType = cellColor & CellColor.typeMask;
    final colorValue = cellColor & CellColor.valueMask;

    switch (colorType) {
      case CellColor.normal:
        return _theme.background;
      case CellColor.named:
      case CellColor.palette:
        return _colorPalette[colorValue];
      case CellColor.rgb:
      default:
        return Color(colorValue | 0xFF000000);
    }
  }
}
