import 'package:derminal/theme.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('renaming and editing any preset preserves its terminal gutters', () {
    const gutters = {
      'DERMINAL Dark': 6,
      'DERMINAL Light': 6,
      'Midnight': 6,
      'Nord': 6,
      'Solarized Light': 6,
      'High Contrast': 0,
      'Compact Pro': 0,
    };
    for (final preset in ThemeSpec.builtIns) {
      final expected = gutters[preset.name]!;
      expect(DerminalTheme(preset).paneGutter, expected, reason: preset.name);
      final edited = preset.copyWith(name: 'My theme', fontSize: 16);
      final synced = ThemeSpec.fromJson(edited.toJson());
      expect(DerminalTheme(synced).paneGutter, expected, reason: preset.name);
    }
  });
}
