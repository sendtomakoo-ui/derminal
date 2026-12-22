import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'motion.dart';
import 'theme.dart';
import 'unsaved_changes.dart';

class ThemeEditorPage extends StatefulWidget {
  const ThemeEditorPage({super.key, required this.app});
  final AppState app;

  @override
  State<ThemeEditorPage> createState() => _ThemeEditorPageState();
}

enum _Action { duplicate, rename, delete, import, export, reset }

class _ThemeEditorPageState extends State<ThemeEditorPage> {
  AppState get app => widget.app;
  ThemeSpec? _draft;
  ThemeSpec get spec => _draft ?? app.themeSpec;
  String? _editing;

  // A synced theme may share a name with, but not be, a saved local theme.
  String? get _customName => _draft != null
      ? _editing
      : app.customThemes
            .where(
              (item) =>
                  item.name == spec.name &&
                  item.copyWith(fontSize: spec.fontSize).encode() ==
                      spec.encode(),
            )
            .firstOrNull
            ?.name;

  void _edit(ThemeSpec next) => setState(() {
    _editing = _customName;
    _draft = next;
  });

  void _reset() => setState(() {
    _draft = null;
    _editing = null;
  });

  void _message(String text, AnimationStyle notice) {
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text)),
        snackBarAnimationStyle: notice,
      );
  }

  Future<void> _name(
    ThemeSpec source, {
    String? replacing,
    bool imported = false,
  }) async {
    var name = replacing ?? (imported ? source.name : '${source.name} copy');
    if (name.length > 48) name = '';
    String? error;
    final saved = await appDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          void save() {
            try {
              app.saveCustomTheme(
                source.copyWith(name: name),
                replacing: replacing,
              );
              if (!imported && source.fontSize != app.fontSize) {
                app.setFont(source.fontSize);
              }
              Navigator.pop(context, true);
            } on FormatException catch (e) {
              update(() => error = e.message);
            }
          }

          return AlertDialog(
            insetPadding: const EdgeInsets.all(16),
            scrollable: true,
            title: Text(
              imported
                  ? 'Import theme'
                  : replacing == null
                  ? 'Save a copy'
                  : 'Rename theme',
            ),
            content: TextFormField(
              autofocus: true,
              initialValue: name,
              maxLength: 48,
              decoration: InputDecoration(
                labelText: 'Theme name',
                errorText: error,
                errorMaxLines: 3,
              ),
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => save(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: save,
                child: const Text('Save and apply'),
              ),
            ],
          );
        },
      ),
    );
    if (mounted && saved == true) _reset();
  }

  Future<bool> _confirm(String title, String action) async =>
      await appDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _action(_Action action) async {
    final notice = Motion.native(context, Motion.snackbarStyle);
    final name = _customName;
    switch (action) {
      case _Action.duplicate:
        await _name(spec);
      case _Action.rename:
        if (name != null) await _name(spec, replacing: name);
      case _Action.delete:
        if (name != null &&
            await _confirm('Delete theme "$name"?', 'Delete') &&
            mounted) {
          app.deleteCustomTheme(name);
          _reset();
        }
      case _Action.reset:
        _reset();
      case _Action.export:
        try {
          await Clipboard.setData(ClipboardData(text: spec.encode()));
          if (mounted) _message('DERMINAL copied the theme JSON.', notice);
        } on PlatformException {
          if (mounted) _message('DERMINAL could not copy the theme.', notice);
        }
      case _Action.import:
        try {
          final data = await Clipboard.getData(Clipboard.kTextPlain);
          if (!mounted) return;
          await _name(ThemeSpec.decode(data?.text ?? ''), imported: true);
        } on FormatException {
          _message(
            'The theme JSON is invalid. Use version 1, up to 64 KiB.',
            notice,
          );
        } on PlatformException {
          if (mounted) {
            _message('DERMINAL could not read the clipboard.', notice);
          }
        }
    }
  }

  void _save() {
    final name = _customName;
    if (name == null) {
      _name(spec);
    } else {
      app.saveCustomTheme(spec, replacing: name);
      if (spec.fontSize != app.fontSize) app.setFont(spec.fontSize);
      _reset();
    }
  }

  Future<void> _pick(
    String label,
    Color value,
    ValueChanged<Color> apply, {
    bool alpha = false,
  }) async {
    final color = await appDialog<Color>(
      context: context,
      builder: (_) => _ColorDialog(label: label, value: value, alpha: alpha),
    );
    if (mounted && color != null && color != value) apply(color);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: app,
    builder: (context, _) => UnsavedChanges(
      dirty: _draft != null && spec.encode() != app.themeSpec.encode(),
      child: _editor(context),
    ),
  );

  Widget _editor(BuildContext context) {
    final custom = _customName != null;
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: const Text('Theme editor'),
        actions: [
          TextButton(
            onPressed: _draft == null ? null : _save,
            child: const Text('Save'),
          ),
          PopupMenuButton<_Action>(
            popUpAnimationStyle: Motion.popupStyle(context),
            tooltip: 'Theme actions',
            onSelected: _action,
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: _Action.duplicate,
                child: Text('Duplicate'),
              ),
              if (custom)
                const PopupMenuItem(
                  value: _Action.rename,
                  child: Text('Rename'),
                ),
              if (custom)
                const PopupMenuItem(
                  value: _Action.delete,
                  child: Text('Delete'),
                ),
              if (_draft != null)
                const PopupMenuItem(
                  value: _Action.reset,
                  child: Text('Discard changes'),
                ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: _Action.import,
                child: Text('Import from clipboard'),
              ),
              const PopupMenuItem(
                value: _Action.export,
                child: Text('Export to clipboard'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 780;
            final overview = SingleChildScrollView(child: _overview());
            final controls = DefaultTabController(
              length: 4,
              child: Column(
                children: [
                  const TabBar(
                    labelPadding: EdgeInsets.zero,
                    labelStyle: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                    tabs: [
                      Tab(text: 'Colors'),
                      Tab(text: 'ANSI'),
                      Tab(text: 'Font'),
                      Tab(text: 'Layout'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _section(_colors()),
                        _section(_ansi()),
                        _section(_font()),
                        _section(_layout()),
                      ],
                    ),
                  ),
                ],
              ),
            );
            return Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: wide ? 1080 : 600),
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: overview),
                          const VerticalDivider(width: 1),
                          Expanded(child: controls),
                        ],
                      )
                    : Column(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              // Leave room for all four rows of ANSI swatches.
                              maxHeight: constraints.maxHeight * .4,
                            ),
                            child: overview,
                          ),
                          Expanded(child: controls),
                        ],
                      ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _section(List<Widget> children) => SingleChildScrollView(
    primary: false,
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  Widget _overview() {
    final warnings = spec.contrastWarnings;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PopupMenuButton<ThemeSpec>(
            popUpAnimationStyle: Motion.popupStyle(context),
            tooltip: 'Choose theme',
            onSelected: (theme) async {
              if (_draft != null &&
                  !await _confirm('Discard unsaved changes?', 'Discard')) {
                return;
              }
              if (!mounted) return;
              _reset();
              app.applyTheme(theme);
            },
            itemBuilder: (_) => [
              for (final theme in [...ThemeSpec.builtIns, ...app.customThemes])
                PopupMenuItem(
                  value: theme,
                  child: Row(
                    children: [
                      _swatch(theme.primary),
                      const SizedBox(width: 12),
                      Expanded(child: Text(theme.name)),
                    ],
                  ),
                ),
            ],
            child: SizedBox(
              height: 48,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      spec.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const Icon(Icons.arrow_drop_down),
                ],
              ),
            ),
          ),
          _Preview(theme: DerminalTheme(spec, desktop: app.desktop)),
          if (warnings.isNotEmpty)
            TextButton(
              onPressed: () => appDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  scrollable: true,
                  title: const Text('Low contrast'),
                  content: Text(
                    'WCAG AA requires a contrast ratio of 4.5:1 for normal text. These pairs fall below that ratio:\n\n${warnings.join('\n')}',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Close'),
                    ),
                  ],
                ),
              ),
              child: Text('Low contrast · ${warnings.length} below WCAG AA'),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Motion'),
            trailing: DropdownButton<MotionPreference>(
              value: app.motion,
              items: [
                for (final mode in MotionPreference.values)
                  DropdownMenuItem(value: mode, child: Text(mode.label)),
              ],
              onChanged: (mode) {
                if (mode != null) app.setMotion(mode);
              },
            ),
          ),
          if (app.hostSupports('theme_sync'))
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Sync theme across devices'),
              value: app.syncTheme,
              onChanged: app.setThemeSync,
            ),
        ],
      ),
    );
  }

  Widget _swatch(Color color) => Container(
    width: 24,
    height: 24,
    decoration: BoxDecoration(
      color: color,
      border: Border.all(color: DerminalTheme.of(context).rule),
      borderRadius: BorderRadius.circular(4),
    ),
  );

  List<Widget> _colors() => [
    for (final token in ThemeColor.values) ...[
      if (token == ThemeColor.terminalBackground) const Divider(height: 24),
      InkWell(
        onTap: () => _pick(
          token.label,
          spec.colors[token]!,
          (color) =>
              _edit(spec.copyWith(colors: {...spec.colors, token: color})),
          alpha: token == ThemeColor.selection,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              _swatch(spec.colors[token]!),
              const SizedBox(width: 12),
              Expanded(child: Text(token.label)),
              const SizedBox(width: 6),
              Text(
                colorHex(spec.colors[token]!),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: DerminalTheme.of(context).muted,
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  ];

  List<Widget> _ansi() => [
    for (final start in [0, 8]) ...[
      Text(
        start == 0 ? 'Normal' : 'Bright',
        style: Theme.of(context).textTheme.labelLarge,
      ),
      const SizedBox(height: 8),
      for (final row in [start, start + 4])
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              for (var i = row; i < row + 4; i++) ...[
                if (i > row) const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        padding: EdgeInsets.zero,
                        backgroundColor: spec.ansi[i],
                        foregroundColor: spec.ansi[i].computeLuminance() > .179
                            ? Colors.black
                            : Colors.white,
                        side: BorderSide(color: DerminalTheme.of(context).rule),
                      ),
                      onPressed: () => _pick(
                        'ANSI $i',
                        spec.ansi[i],
                        (color) => _edit(
                          spec.copyWith(ansi: [...spec.ansi]..[i] = color),
                        ),
                      ),
                      child: Text(
                        '$i',
                        semanticsLabel: 'ANSI $i, ${colorHex(spec.ansi[i])}',
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
    ],
  ];

  Widget _choice<T>(
    String label,
    T value,
    List<T> choices,
    ValueChanged<T> select,
  ) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 14),
    child: InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isDense: true,
          isExpanded: true,
          value: value,
          items: [
            for (final item in choices)
              DropdownMenuItem(
                value: item,
                child: Text(
                  item is Enum
                      ? '${item.name[0].toUpperCase()}${item.name.substring(1)}'
                      : '$item',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (item) {
            if (item != null) select(item);
          },
        ),
      ),
    ),
  );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> change,
  ) => Column(
    children: [
      Row(
        children: [
          Expanded(child: Text(label)),
          Text('${value.round()}'),
        ],
      ),
      Slider(
        value: value,
        min: min,
        max: max,
        divisions: (max - min).round(),
        label: '${value.round()}',
        onChanged: change,
      ),
    ],
  );

  List<Widget> _font() => [
    _choice(
      'Terminal font',
      spec.fontFamily,
      ThemeSpec.fonts,
      (v) => _edit(spec.copyWith(fontFamily: v)),
    ),
    _slider(
      'Font size',
      spec.fontSize,
      9,
      28,
      (v) => _edit(spec.copyWith(fontSize: v)),
    ),
  ];

  List<Widget> _layout() {
    final l = spec.layout;
    void change(LayoutSpec layout) => _edit(spec.copyWith(layout: layout));
    return [
      _choice(
        'Density',
        l.density,
        LayoutDensity.values,
        (v) => change(l.copyWith(density: v)),
      ),
      _choice(
        'Desktop sidebar',
        l.sidebarSide,
        SidebarSide.values,
        (v) => change(l.copyWith(sidebarSide: v)),
      ),
      _choice(
        'Session list',
        l.sessionListStyle,
        SessionListStyle.values,
        (v) => change(l.copyWith(sessionListStyle: v)),
      ),
      _choice(
        'Tab style',
        l.headerStyle,
        HeaderStyle.values,
        (v) => change(l.copyWith(headerStyle: v)),
      ),
      _choice(
        'Android keyboard row',
        l.keyboardRowLayout,
        KeyboardRowLayout.values,
        (v) => change(l.copyWith(keyboardRowLayout: v)),
      ),
      _slider(
        'Corner radius',
        spec.cornerRadius,
        0,
        24,
        (v) => _edit(spec.copyWith(cornerRadius: v)),
      ),
      _slider(
        'Terminal padding',
        l.terminalPadding,
        0,
        24,
        (v) => change(l.copyWith(terminalPadding: v)),
      ),
    ];
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.theme});
  final DerminalTheme theme;

  @override
  Widget build(BuildContext context) {
    final s = theme.spec;
    final font = theme.terminalStyle;
    return Semantics(
      label: 'Live preview',
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: s.background,
          border: Border.all(color: s.border),
          borderRadius: BorderRadius.circular(s.cornerRadius),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ColoredBox(
              color: s.surface,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: s.layout.spacing / 2,
                ),
                child: Row(
                  children: [
                    Icon(Icons.terminal, size: 18, color: s.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'PowerShell',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: s.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Icon(Icons.add, size: 18, color: s.onSurfaceVariant),
                  ],
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.all(s.layout.spacing / 2),
              child: ColoredBox(
                color: s.terminalBackground,
                child: Padding(
                  padding: EdgeInsets.all(s.layout.terminalPadding),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: 'PS ~> ',
                          style: TextStyle(color: s.ansi[6]),
                        ),
                        const TextSpan(text: 'git status\n'),
                        TextSpan(
                          text: 'On branch ',
                          style: TextStyle(color: s.ansi[2]),
                        ),
                        TextSpan(
                          text: 'main',
                          style: TextStyle(backgroundColor: s.selection),
                        ),
                        TextSpan(
                          text: ' ',
                          style: TextStyle(backgroundColor: s.cursor),
                        ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: font.fontFamily,
                      fontFamilyFallback: font.fontFamilyFallback,
                      fontSize: font.fontSize,
                      height: font.height,
                      color: s.foreground,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ColorDialog extends StatefulWidget {
  const _ColorDialog({
    required this.label,
    required this.value,
    required this.alpha,
  });
  final String label;
  final Color value;
  final bool alpha;

  @override
  State<_ColorDialog> createState() => _ColorDialogState();
}

class _ColorDialogState extends State<_ColorDialog> {
  late Color color = widget.value;
  late final hex = TextEditingController(text: colorHex(color));
  String? error;

  @override
  void dispose() {
    hex.dispose();
    super.dispose();
  }

  void _parse(String value) => setState(() {
    final raw = value.trim();
    try {
      color = parseThemeColor(
        raw.startsWith('#') ? raw : '#$raw',
        alpha: widget.alpha,
      );
      error = null;
    } on FormatException {
      error = widget.alpha ? 'Use #RRGGBB or #AARRGGBB.' : 'Use #RRGGBB.';
    }
  });

  Widget _channel(String name, int shift) {
    final value = (color.toARGB32() >> shift) & 255;
    return Row(
      children: [
        Text(name),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            max: 255,
            divisions: 255,
            label: '$value',
            onChanged: (v) => setState(() {
              color = Color(
                (color.toARGB32() & ~(255 << shift)) | (v.round() << shift),
              );
              hex.text = colorHex(color);
              error = null;
            }),
          ),
        ),
        SizedBox(width: 44, child: Text('$value', textAlign: TextAlign.end)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    insetPadding: const EdgeInsets.all(16),
    title: Text(widget.label),
    content: SizedBox(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: 44,
            margin: const EdgeInsets.only(bottom: 18),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: DerminalTheme.of(context).rule),
            ),
          ),
          TextField(
            controller: hex,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Hex',
              errorText: error,
              errorMaxLines: 2,
            ),
            onChanged: _parse,
            onSubmitted: (_) {
              if (error == null) Navigator.pop(context, color);
            },
          ),
          _channel('Red', 16),
          _channel('Green', 8),
          _channel('Blue', 0),
          if (widget.alpha) _channel('Alpha', 24),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: error == null ? () => Navigator.pop(context, color) : null,
        child: const Text('Done'),
      ),
    ],
  );
}
