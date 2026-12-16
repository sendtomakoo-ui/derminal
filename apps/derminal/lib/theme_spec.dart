import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'protocol.dart' show Json;

enum LayoutDensity { compact, comfortable, spacious }

enum SidebarSide { left, right }

enum SessionListStyle { cards, compact }

enum HeaderStyle { tabs, underline, pills }

enum KeyboardRowLayout { standard, compact, split }

enum ThemeColor {
  background('Background'),
  onBackground('Background text'),
  surface('Panel'),
  onSurface('Panel text'),
  surfaceVariant('Secondary panel'),
  onSurfaceVariant('Secondary panel text'),
  primary('Accent'),
  onPrimary('Accent text'),
  border('Border'),
  error('Error'),
  onError('Error text'),
  success('Success'),
  onSuccess('Success text'),
  warning('Warning'),
  onWarning('Warning text'),
  terminalBackground('Terminal background'),
  foreground('Foreground'),
  cursor('Cursor'),
  selection('Selection');

  const ThemeColor(this.label);
  final String label;
}

const _invalid = FormatException(
  'Invalid or incomplete theme. Check the JSON and version.',
);

double _range(Object? value, double min, double max) {
  if (value is! num || !value.isFinite || value < min || value > max) {
    throw _invalid;
  }
  return value.toDouble();
}

T _choice<T extends Enum>(Object? value, List<T> choices) =>
    choices.asNameMap()[value] ?? (throw _invalid);

class LayoutSpec {
  const LayoutSpec({
    this.density = LayoutDensity.comfortable,
    this.sidebarSide = SidebarSide.left,
    this.sessionListStyle = SessionListStyle.cards,
    this.headerStyle = HeaderStyle.tabs,
    this.keyboardRowLayout = KeyboardRowLayout.standard,
    this.terminalPadding = 4,
  });

  final LayoutDensity density;
  final SidebarSide sidebarSide;
  final SessionListStyle sessionListStyle;
  final HeaderStyle headerStyle;
  final KeyboardRowLayout keyboardRowLayout;
  final double terminalPadding;

  double get spacing => switch (density) {
    LayoutDensity.compact => 8,
    LayoutDensity.comfortable => 12,
    LayoutDensity.spacious => 16,
  };

  LayoutSpec copyWith({
    LayoutDensity? density,
    SidebarSide? sidebarSide,
    SessionListStyle? sessionListStyle,
    HeaderStyle? headerStyle,
    KeyboardRowLayout? keyboardRowLayout,
    double? terminalPadding,
  }) => LayoutSpec(
    density: density ?? this.density,
    sidebarSide: sidebarSide ?? this.sidebarSide,
    sessionListStyle: sessionListStyle ?? this.sessionListStyle,
    headerStyle: headerStyle ?? this.headerStyle,
    keyboardRowLayout: keyboardRowLayout ?? this.keyboardRowLayout,
    terminalPadding: terminalPadding ?? this.terminalPadding,
  );

  Json toJson() => {
    'density': density.name,
    'sidebarSide': sidebarSide.name,
    'sessionListStyle': sessionListStyle.name,
    'headerStyle': headerStyle.name,
    'keyboardRowLayout': keyboardRowLayout.name,
    'terminalPadding': terminalPadding,
  };

  factory LayoutSpec.fromJson(Object? data) {
    if (data is! Json) throw _invalid;
    return LayoutSpec(
      density: _choice(data['density'], LayoutDensity.values),
      sidebarSide: _choice(data['sidebarSide'], SidebarSide.values),
      sessionListStyle: _choice(
        data['sessionListStyle'],
        SessionListStyle.values,
      ),
      headerStyle: _choice(data['headerStyle'], HeaderStyle.values),
      keyboardRowLayout: _choice(
        data['keyboardRowLayout'],
        KeyboardRowLayout.values,
      ),
      terminalPadding: _range(data['terminalPadding'], 0, 24),
    );
  }
}

String colorHex(Color color) {
  final hex = color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase();
  return '#${hex.startsWith('FF') ? hex.substring(2) : hex}';
}

Color parseThemeColor(Object? value, {bool alpha = false}) {
  if (value is! String ||
      !RegExp(r'^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$').hasMatch(value)) {
    throw _invalid;
  }
  final argb = int.parse(value.substring(1), radix: 16);
  if (value.length == 7) return Color(0xff000000 | argb);
  if (!alpha && argb < 0xff000000) throw _invalid;
  return Color(argb);
}

double contrastRatio(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

class ThemeSpec {
  ThemeSpec._({
    required this.name,
    required Map<ThemeColor, Color> colors,
    required List<Color> ansi,
    required this.fontFamily,
    required this.fontSize,
    required this.cornerRadius,
    required this.layout,
  }) : colors = Map.unmodifiable(colors),
       ansi = List.unmodifiable(ansi) {
    if (name.trim().isEmpty ||
        name.length > 48 ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(name)) {
      throw const FormatException('Use a theme name of 1 to 48 characters.');
    }
    if (!fonts.contains(fontFamily) ||
        ansi.length != 16 ||
        colors.length != ThemeColor.values.length) {
      throw _invalid;
    }
    _range(fontSize, 9, 28);
    _range(cornerRadius, 0, 24);
    _range(layout.terminalPadding, 0, 24);
  }

  static const maxBytes = 64 * 1024;
  static const fonts = [
    'System',
    'Cascadia Mono',
    'Consolas',
    'monospace',
    'JetBrains Mono',
  ];
  final String name;
  final Map<ThemeColor, Color> colors;
  final List<Color> ansi;
  final String fontFamily;
  final double fontSize;
  final double cornerRadius;
  final LayoutSpec layout;

  Color get background => colors[ThemeColor.background]!;
  Color get onBackground => colors[ThemeColor.onBackground]!;
  Color get surface => colors[ThemeColor.surface]!;
  Color get onSurface => colors[ThemeColor.onSurface]!;
  Color get surfaceVariant => colors[ThemeColor.surfaceVariant]!;
  Color get onSurfaceVariant => colors[ThemeColor.onSurfaceVariant]!;
  Color get primary => colors[ThemeColor.primary]!;
  Color get onPrimary => colors[ThemeColor.onPrimary]!;
  Color get border => colors[ThemeColor.border]!;
  Color get error => colors[ThemeColor.error]!;
  Color get onError => colors[ThemeColor.onError]!;
  Color get success => colors[ThemeColor.success]!;
  Color get onSuccess => colors[ThemeColor.onSuccess]!;
  Color get warning => colors[ThemeColor.warning]!;
  Color get onWarning => colors[ThemeColor.onWarning]!;
  Color get terminalBackground => colors[ThemeColor.terminalBackground]!;
  Color get foreground => colors[ThemeColor.foreground]!;
  Color get cursor => colors[ThemeColor.cursor]!;
  Color get selection => colors[ThemeColor.selection]!;
  bool get isDark => background.computeLuminance() < .179;

  List<String> get contrastWarnings {
    final warnings = <String>[];
    void check(String label, Color text, Color fill) {
      final ratio = contrastRatio(text, fill);
      if (ratio < 4.5) warnings.add('$label, ${ratio.toStringAsFixed(2)}:1');
    }

    check('Background', onBackground, background);
    check('Panel', onSurface, surface);
    check('Secondary panel', onSurfaceVariant, surfaceVariant);
    check('Accent', onPrimary, primary);
    check('Accent on panel', primary, surface);
    check('Error', onError, error);
    check('Success', onSuccess, success);
    check('Warning', onWarning, warning);
    check('Terminal', foreground, terminalBackground);
    return warnings;
  }

  ThemeSpec copyWith({
    String? name,
    Map<ThemeColor, Color>? colors,
    List<Color>? ansi,
    String? fontFamily,
    double? fontSize,
    double? cornerRadius,
    LayoutSpec? layout,
  }) => ThemeSpec._(
    name: name?.trim() ?? this.name,
    colors: colors ?? this.colors,
    ansi: ansi ?? this.ansi,
    fontFamily: fontFamily ?? this.fontFamily,
    fontSize: fontSize ?? this.fontSize,
    cornerRadius: cornerRadius ?? this.cornerRadius,
    layout: layout ?? this.layout,
  );

  Json toJson() => {
    'version': 1,
    'name': name,
    'colors': {
      for (final entry in colors.entries) entry.key.name: colorHex(entry.value),
    },
    'ansi': ansi.map(colorHex).toList(),
    'fontFamily': fontFamily,
    'fontSize': fontSize,
    'cornerRadius': cornerRadius,
    'layout': layout.toJson(),
  };

  String encode() => jsonEncode(toJson());

  factory ThemeSpec.decode(String raw) {
    if (raw.length > maxBytes || utf8.encode(raw).length > maxBytes) {
      throw const FormatException('Theme JSON exceeds 64 KiB.');
    }
    return ThemeSpec.fromJson(jsonDecode(raw));
  }

  factory ThemeSpec.fromJson(Object? data) {
    if (data is! Json || data['version'] is! int || data['version'] != 1) {
      throw _invalid;
    }
    final colors = data['colors'];
    final ansi = data['ansi'];
    final name = data['name'];
    final font = data['fontFamily'];
    if (colors is! Json ||
        ansi is! List ||
        ansi.length != 16 ||
        name is! String ||
        font is! String) {
      throw _invalid;
    }
    return ThemeSpec._(
      name: name.trim(),
      colors: {
        for (final key in ThemeColor.values)
          key: parseThemeColor(
            colors[key.name],
            alpha: key == ThemeColor.selection,
          ),
      },
      ansi: [for (final color in ansi) parseThemeColor(color)],
      fontFamily: font,
      fontSize: _range(data['fontSize'], 9, 28),
      cornerRadius: _range(data['cornerRadius'], 0, 24),
      layout: LayoutSpec.fromJson(data['layout']),
    );
  }

  static ThemeSpec get dark => builtIns[0];
  static ThemeSpec get light => builtIns[1];

  // The first eight ANSI entries are normal, the next eight are bright.
  static final builtIns = List<ThemeSpec>.unmodifiable([
    _preset(
      'DERMINAL Dark',
      background: 0x101317,
      surface: 0x171c22,
      variant: 0x222b34,
      border: 0x303942,
      text: 0xe1e9ef,
      secondary: 0xa2afbb,
      accent: 0x55e5f5,
      error: 0xf4a7a5,
      success: 0xa4cfb6,
      warning: 0xeac080,
      ansi:
          '101317 f4a7a5 a4cfb6 eac080 a7bcfd d5b6e6 55e5f5 e1e9ef '
          'a2afbb f4a7a5 a4cfb6 eac080 bfd0ff e3c7f2 55e5f5 e1e9ef',
    ),
    _preset(
      'DERMINAL Light',
      background: 0xf6f8fa,
      surface: 0xedf1f4,
      variant: 0xe1e9ef,
      border: 0xbfcad2,
      text: 0x192735,
      secondary: 0x475b69,
      accent: 0x006978,
      error: 0xa62e36,
      success: 0x326844,
      warning: 0x815200,
      layout: const LayoutSpec(terminalPadding: 6),
      ansi:
          'f6f8fa a62e36 326844 815200 324c9e 7b4d88 006978 192735 '
          '475b69 a62e36 326844 815200 2b4899 784687 006978 192735',
    ),
    _preset(
      'Midnight',
      background: 0x191925,
      surface: 0x262638,
      variant: 0x36364c,
      border: 0x50516d,
      text: 0xf5f3fa,
      secondary: 0xc3c3da,
      accent: 0xc6a6ff,
      error: 0xff8499,
      success: 0x79edb1,
      warning: 0xffcc82,
      radius: 14,
      font: 'JetBrains Mono',
      layout: const LayoutSpec(
        sidebarSide: SidebarSide.right,
        headerStyle: HeaderStyle.pills,
        keyboardRowLayout: KeyboardRowLayout.split,
        terminalPadding: 12,
      ),
      ansi:
          '191925 ff7791 65e4a6 ffcb88 96aaff c69bff 8be9fd e2e2f0 '
          '8184a4 ff9dab 95ffbc fff0ae becaff ecbdff a7fcff ffffff',
    ),
    _preset(
      'Nord',
      background: 0x272e3a,
      surface: 0x303947,
      variant: 0x3b4658,
      border: 0x52637b,
      text: 0xeceff4,
      secondary: 0xc2cfdf,
      accent: 0x88c8dd,
      error: 0xf79ca5,
      success: 0xa3be8c,
      warning: 0xebcb8b,
      radius: 8,
      layout: const LayoutSpec(
        density: LayoutDensity.spacious,
        headerStyle: HeaderStyle.underline,
        terminalPadding: 14,
      ),
      ansi:
          '2e3440 e1828a a3be8c ebcb8b 81a1c1 b48ead 88c0d0 e5e9f0 '
          '75839e f79ca5 bde4a3 f6dfac 9fbfea dbacd2 8fdddd eceff4',
    ),
    _preset(
      'Solarized Light',
      background: 0xfdf6e3,
      surface: 0xeee8d5,
      variant: 0xe6deca,
      border: 0xbfb69f,
      text: 0x073642,
      secondary: 0x445b60,
      accent: 0x006a70,
      error: 0xb72b32,
      success: 0x516900,
      warning: 0x875900,
      radius: 3,
      layout: const LayoutSpec(
        sessionListStyle: SessionListStyle.compact,
        headerStyle: HeaderStyle.underline,
        terminalPadding: 10,
      ),
      ansi:
          '073642 c53833 647900 926500 1766a3 b33076 167471 586e75 '
          '657b83 cb4b16 859900 b58900 268bd2 6c71c4 2aa198 002b36',
    ),
    _preset(
      'High Contrast',
      background: 0x000000,
      surface: 0x090909,
      variant: 0x191919,
      border: 0xffffff,
      text: 0xffffff,
      secondary: 0xffffff,
      accent: 0xffec48,
      error: 0xff8484,
      success: 0x78ff9b,
      warning: 0xffcf66,
      radius: 0,
      size: 17,
      layout: const LayoutSpec(
        density: LayoutDensity.spacious,
        keyboardRowLayout: KeyboardRowLayout.split,
        terminalPadding: 8,
      ),
      ansi:
          '000000 ff6666 6aff84 ffe74d 80aaff ff8bff 50ecff ffffff '
          'ababab ffa3a3 aaffaa ffff88 bbddff ffbbff aaffff ffffff',
    ),
    _preset(
      'Compact Pro',
      background: 0x101816,
      surface: 0x182420,
      variant: 0x21312c,
      border: 0x385148,
      text: 0xe0efe8,
      secondary: 0xaac4ba,
      accent: 0x6fe6b5,
      error: 0xff9686,
      success: 0x9dde99,
      warning: 0xf2bf72,
      radius: 2,
      size: 12,
      font: 'JetBrains Mono',
      layout: const LayoutSpec(
        density: LayoutDensity.compact,
        sessionListStyle: SessionListStyle.compact,
        headerStyle: HeaderStyle.underline,
        keyboardRowLayout: KeyboardRowLayout.compact,
        terminalPadding: 2,
      ),
      ansi:
          '101816 f0857d 9dde99 f2bf72 84b4e8 cc9eee 6fe6b5 d0e0d8 '
          '7b958b ffa398 b8ffbc ffda94 a7cdfa e7bfff 98fede f2fff9',
    ),
  ]);
}

ThemeSpec _preset(
  String name, {
  required int background,
  required int surface,
  required int variant,
  required int border,
  required int text,
  required int secondary,
  required int accent,
  required int error,
  required int success,
  required int warning,
  required String ansi,
  double size = 14,
  double radius = 5,
  String font = 'System',
  LayoutSpec layout = const LayoutSpec(),
}) {
  Color rgb(int value) => Color(0xff000000 | value);
  return ThemeSpec._(
    name: name,
    colors: {
      ThemeColor.background: rgb(background),
      ThemeColor.onBackground: rgb(text),
      ThemeColor.surface: rgb(surface),
      ThemeColor.onSurface: rgb(text),
      ThemeColor.surfaceVariant: rgb(variant),
      ThemeColor.onSurfaceVariant: rgb(secondary),
      ThemeColor.primary: rgb(accent),
      ThemeColor.onPrimary: rgb(background),
      ThemeColor.border: rgb(border),
      ThemeColor.error: rgb(error),
      ThemeColor.onError: rgb(background),
      ThemeColor.success: rgb(success),
      ThemeColor.onSuccess: rgb(background),
      ThemeColor.warning: rgb(warning),
      ThemeColor.onWarning: rgb(background),
      ThemeColor.terminalBackground: rgb(background),
      ThemeColor.foreground: rgb(text),
      ThemeColor.cursor: rgb(accent),
      ThemeColor.selection: Color(0x4d000000 | accent),
    },
    ansi: [for (final hex in ansi.split(' ')) rgb(int.parse(hex, radix: 16))],
    fontFamily: font,
    fontSize: size,
    cornerRadius: radius,
    layout: layout,
  );
}
