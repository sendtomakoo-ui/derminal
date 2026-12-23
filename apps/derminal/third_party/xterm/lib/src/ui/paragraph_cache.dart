import 'dart:ui';

import 'package:flutter/widgets.dart';

/// The oldest entry is first. Cache rejected runs too, so a font that does
/// not fit the grid is not shaped and checked again on every frame.
class ParagraphCache<K> {
  ParagraphCache(this.maximumSize);

  final int maximumSize;
  final _cache = <K, Paragraph?>{};

  Paragraph? get(K key, Paragraph? Function() create) {
    if (_cache.containsKey(key)) {
      final paragraph = _cache.remove(key);
      return _cache[key] = paragraph;
    }
    if (_cache.length == maximumSize) {
      _cache.remove(_cache.keys.first)?.dispose();
    }
    return _cache[key] = create();
  }

  static Paragraph layout(String text, TextStyle style, TextScaler textScaler) {
    final builder = ParagraphBuilder(style.getParagraphStyle());
    builder.pushStyle(style.getTextStyle(textScaler: textScaler));
    builder.addText(text);
    final paragraph = builder.build();
    paragraph.layout(ParagraphConstraints(width: double.infinity));
    return paragraph;
  }

  void clear() {
    for (final paragraph in _cache.values) {
      paragraph?.dispose();
    }
    _cache.clear();
  }
}
