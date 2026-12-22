import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'motion.dart';
import 'terminal_keys.dart';
import 'unsaved_changes.dart';

enum KeyboardPreset {
  terminal('Terminal'),
  fullPc('Full PC');

  const KeyboardPreset(this.label);
  final String label;
}

enum KeyboardLayer {
  core('Core keys'),
  modifiers('Modifiers'),
  letters('Letters'),
  numbers('Numbers'),
  symbols('Symbols'),
  navigation('Navigation'),
  functions('Function keys'),
  numpad('Number pad');

  const KeyboardLayer(this.label);
  final String label;
}

class KeyboardBinding {
  const KeyboardBinding(this.key, {this.mapped, this.custom});

  final VtKey key;
  final VtKey? mapped;
  final String? custom;
  VtKey get target => mapped ?? key;

  Map<String, Object> toJson() => {
    'key': key.name,
    'mapped': ?mapped?.name,
    'custom': ?custom,
  };

  factory KeyboardBinding.fromJson(Map<String, dynamic> json) {
    final mapped = json['mapped'] as String?;
    final custom = json['custom'] as String?;
    if (custom != null && (mapped != null || !_validCustom(custom))) {
      throw const FormatException('Invalid custom key text.');
    }
    return KeyboardBinding(
      VtKey.values.byName(json['key'] as String),
      mapped: mapped == null ? null : VtKey.values.byName(mapped),
      custom: custom,
    );
  }
}

bool _validCustom(String text) =>
    text.isNotEmpty &&
    text.length <= 65536 &&
    utf8.encode(text).length <= 65536;

final _defaults = <KeyboardLayer, List<KeyboardBinding>>{
  for (final layer in KeyboardLayer.values)
    layer: List.unmodifiable(_defaultKeys(layer).map(KeyboardBinding.new)),
};

List<VtKey> _defaultKeys(KeyboardLayer layer) => switch (layer) {
  KeyboardLayer.core => const [
    VtKey.escape,
    VtKey.tab,
    VtKey.shiftTab,
    VtKey.interrupt,
    VtKey.control,
    VtKey.up,
    VtKey.down,
    VtKey.left,
    VtKey.right,
    VtKey.enter,
    VtKey.backspace,
  ],
  KeyboardLayer.modifiers => const [
    VtKey.control,
    VtKey.alt,
    VtKey.shift,
    VtKey.meta,
    VtKey.capsLock,
  ],
  KeyboardLayer.letters => [
    for (final code in 'qwertyuiopasdfghjklzxcvbnm'.codeUnits)
      VtKey.values[VtKey.a.index + code - 97],
    VtKey.space,
  ],
  KeyboardLayer.numbers => VtKey.values.sublist(
    VtKey.zero.index,
    VtKey.nine.index + 1,
  ),
  KeyboardLayer.symbols => VtKey.values.sublist(
    VtKey.minus.index,
    VtKey.tilde.index + 1,
  ),
  KeyboardLayer.navigation => const [
    VtKey.escape,
    VtKey.tab,
    VtKey.shiftTab,
    VtKey.enter,
    VtKey.backspace,
    VtKey.insert,
    VtKey.delete,
    VtKey.home,
    VtKey.end,
    VtKey.pageUp,
    VtKey.pageDown,
    VtKey.left,
    VtKey.up,
    VtKey.down,
    VtKey.right,
    VtKey.printScreen,
    VtKey.pause,
    VtKey.windows,
  ],
  KeyboardLayer.functions => VtKey.values.sublist(
    VtKey.f1.index,
    VtKey.f12.index + 1,
  ),
  KeyboardLayer.numpad => VtKey.values.sublist(VtKey.pad0.index),
};

class KeyboardPreferences {
  const KeyboardPreferences({
    this.preset = KeyboardPreset.terminal,
    this.keySize = 48,
    this.sticky = false,
    this.backspaceIsBs = false,
    this.repeat = true,
    this.layouts = const {},
  });

  static const _storageKey = 'terminalKeyboard';
  static const _version = 1;
  static const sizes = [48, 56, 64, 72];
  static const maxKeys = 128;
  final KeyboardPreset preset;
  final int keySize;
  final bool sticky;
  final bool backspaceIsBs;
  final bool repeat;
  final Map<KeyboardLayer, List<KeyboardBinding>> layouts;

  List<KeyboardBinding> keys(KeyboardLayer layer) =>
      layouts[layer] ?? _defaults[layer]!;

  KeyboardPreferences copyWith({
    KeyboardPreset? preset,
    int? keySize,
    bool? sticky,
    bool? backspaceIsBs,
    bool? repeat,
    Map<KeyboardLayer, List<KeyboardBinding>>? layouts,
  }) => KeyboardPreferences(
    preset: preset ?? this.preset,
    keySize: keySize ?? this.keySize,
    sticky: sticky ?? this.sticky,
    backspaceIsBs: backspaceIsBs ?? this.backspaceIsBs,
    repeat: repeat ?? this.repeat,
    layouts: layouts ?? this.layouts,
  );

  static Future<KeyboardPreferences> load() async {
    try {
      final store = await SharedPreferences.getInstance();
      final raw = store.getString(_storageKey);
      if (raw == null) return const KeyboardPreferences();
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final size = json['keySize'] as int;
      if (json['version'] != _version || !sizes.contains(size)) {
        return const KeyboardPreferences();
      }
      final layouts = <KeyboardLayer, List<KeyboardBinding>>{};
      for (final entry in (json['layouts'] as Map<String, dynamic>).entries) {
        final keys = entry.value as List<dynamic>;
        if (keys.length > maxKeys) return const KeyboardPreferences();
        layouts[KeyboardLayer.values.byName(entry.key)] = List.unmodifiable(
          keys.map(
            (key) => KeyboardBinding.fromJson(key as Map<String, dynamic>),
          ),
        );
      }
      return KeyboardPreferences(
        preset: KeyboardPreset.values.byName(json['preset'] as String),
        keySize: size,
        sticky: json['sticky'] as bool,
        backspaceIsBs: json['backspaceIsBs'] as bool,
        repeat: json['repeat'] as bool,
        layouts: layouts,
      );
    } catch (_) {
      return const KeyboardPreferences();
    }
  }

  String _encode() => jsonEncode({
    'version': _version,
    'preset': preset.name,
    'keySize': keySize,
    'sticky': sticky,
    'backspaceIsBs': backspaceIsBs,
    'repeat': repeat,
    'layouts': {
      for (final entry in layouts.entries)
        entry.key.name: [for (final binding in entry.value) binding.toJson()],
    },
  });

  Future<bool> save() async {
    final store = await SharedPreferences.getInstance();
    return store.setString(_storageKey, _encode());
  }
}

class KeyboardSettingsScreen extends StatefulWidget {
  const KeyboardSettingsScreen({super.key, required this.preferences});

  final KeyboardPreferences preferences;

  @override
  State<KeyboardSettingsScreen> createState() => _KeyboardSettingsScreenState();
}

class _KeyboardSettingsScreenState extends State<KeyboardSettingsScreen> {
  late KeyboardPreferences _draft = widget.preferences;
  late KeyboardLayer _layer = _draft.preset == KeyboardPreset.terminal
      ? KeyboardLayer.core
      : KeyboardLayer.letters;
  bool _saving = false;

  void _editKeys(void Function(List<KeyboardBinding>) edit) {
    final keys = _draft.keys(_layer).toList();
    edit(keys);
    setState(
      () =>
          _draft = _draft.copyWith(layouts: {..._draft.layouts, _layer: keys}),
    );
  }

  Future<void> _editKey([int? index]) async {
    final binding = index == null ? null : _draft.keys(_layer)[index];
    var selected = binding?.target ?? VtKey.escape;
    var custom = binding?.custom != null;
    var text = binding?.custom ?? '';
    final form = GlobalKey<FormState>();
    final result = await appDialog<KeyboardBinding>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(
            binding == null ? 'Add key' : 'Remap ${binding.key.spokenName}',
          ),
          scrollable: true,
          content: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (binding != null)
                  SwitchListTile(
                    title: const Text('Send custom text'),
                    contentPadding: EdgeInsets.zero,
                    value: custom,
                    onChanged: (value) => update(() => custom = value),
                  ),
                if (custom)
                  TextFormField(
                    initialValue: text,
                    onChanged: (value) => text = value,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Custom text'),
                    validator: (_) => _validCustom(text)
                        ? null
                        : 'Enter up to 64 KiB of text.',
                  )
                else
                  DropdownButtonFormField<VtKey>(
                    initialValue: selected,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Key'),
                    items: [
                      for (final key in VtKey.values)
                        DropdownMenuItem(
                          value: key,
                          child: Text(key.spokenName),
                        ),
                    ],
                    onChanged: (key) {
                      if (key != null) selected = key;
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                Navigator.pop(
                  context,
                  KeyboardBinding(
                    binding?.key ?? selected,
                    mapped:
                        !custom && binding != null && binding.key != selected
                        ? selected
                        : null,
                    custom: custom ? text : null,
                  ),
                );
              },
              child: Text(binding == null ? 'Add selected key' : 'Apply remap'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || result == null) return;
    _editKeys((keys) {
      if (index == null) {
        keys.add(result);
      } else {
        keys[index] = result;
      }
    });
  }

  Future<void> _save() async {
    final notice = Motion.native(context, Motion.snackbarStyle);
    setState(() => _saving = true);
    var saved = false;
    try {
      saved = await _draft.save();
    } catch (_) {
      // Keep the draft open so the user can try again.
    }
    if (!mounted) return;
    if (saved) {
      Navigator.pop(context, _draft);
    } else {
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save keyboard settings.')),
        snackBarAnimationStyle: notice,
      );
    }
  }

  @override
  Widget build(BuildContext context) => UnsavedChanges(
    dirty: _draft._encode() != widget.preferences._encode(),
    saving: _saving,
    child: _editor(),
  );

  Widget _editor() {
    final keys = _draft.keys(_layer);
    return Scaffold(
      appBar: AppBar(title: const Text('Terminal keyboard settings')),
      body: SafeArea(
        bottom: false,
        child: ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: keys.length + 1,
          itemBuilder: (_, row) {
            if (row == 0) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _picker(
                    'keyboard-preset',
                    'Preset',
                    _draft.preset,
                    KeyboardPreset.values,
                    (preset) => preset.label,
                    (preset) => setState(() {
                      _draft = _draft.copyWith(preset: preset);
                      _layer = preset == KeyboardPreset.terminal
                          ? KeyboardLayer.core
                          : KeyboardLayer.letters;
                    }),
                  ),
                  _picker(
                    'keyboard-size',
                    'Key size',
                    _draft.keySize,
                    KeyboardPreferences.sizes,
                    (size) => '$size dp',
                    (size) =>
                        setState(() => _draft = _draft.copyWith(keySize: size)),
                  ),
                  SwitchListTile(
                    title: const Text('Sticky modifiers'),
                    subtitle: const Text(
                      'A tap locks the modifier instead of arming it for one key.',
                    ),
                    value: _draft.sticky,
                    onChanged: (value) =>
                        setState(() => _draft = _draft.copyWith(sticky: value)),
                  ),
                  SwitchListTile(
                    title: const Text('Backspace sends BS'),
                    subtitle: const Text('Off: DEL (0x7F). On: BS (0x08).'),
                    value: _draft.backspaceIsBs,
                    onChanged: (value) => setState(
                      () => _draft = _draft.copyWith(backspaceIsBs: value),
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('Repeat held keys'),
                    subtitle: const Text('Arrows, Backspace, and Delete'),
                    value: _draft.repeat,
                    onChanged: (value) =>
                        setState(() => _draft = _draft.copyWith(repeat: value)),
                  ),
                  _picker(
                    'keyboard-edit-layer',
                    'Edit keys on layer',
                    _layer,
                    [
                      for (final layer in KeyboardLayer.values)
                        if (_draft.preset == KeyboardPreset.terminal ||
                            layer != KeyboardLayer.core)
                          layer,
                    ],
                    (layer) => layer.label,
                    (layer) => setState(() => _layer = layer),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: keys.length < KeyboardPreferences.maxKeys
                          ? () => _editKey()
                          : null,
                      icon: const Icon(Icons.add),
                      label: const Text('Add key'),
                    ),
                  ),
                ],
              );
            }
            final index = row - 1;
            final binding = keys[index];
            return FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      binding.custom != null
                          ? '${binding.key.spokenName} (custom text)'
                          : binding.mapped != null
                          ? '${binding.key.spokenName} → ${binding.target.spokenName}'
                          : binding.key.spokenName,
                    ),
                  ),
                  _action(
                    Icons.edit,
                    'Remap ${binding.key.spokenName}',
                    () => _editKey(index),
                  ),
                  _action(
                    Icons.arrow_upward,
                    'Move ${binding.key.spokenName} up',
                    index == 0
                        ? null
                        : () => _editKeys(
                            (keys) =>
                                keys.insert(index - 1, keys.removeAt(index)),
                          ),
                  ),
                  _action(
                    Icons.arrow_downward,
                    'Move ${binding.key.spokenName} down',
                    index + 1 == keys.length
                        ? null
                        : () => _editKeys(
                            (keys) =>
                                keys.insert(index + 1, keys.removeAt(index)),
                          ),
                  ),
                  _action(
                    Icons.remove_circle_outline,
                    'Remove ${binding.key.spokenName}',
                    () => _editKeys((keys) => keys.removeAt(index)),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 4,
            children: [
              TextButton(
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        _draft = const KeyboardPreferences();
                        _layer = KeyboardLayer.core;
                      }),
                child: const Text('Restore defaults'),
              ),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: const Text('Save keyboard settings'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _picker<T>(
    String key,
    String label,
    T value,
    List<T> values,
    String Function(T) name,
    ValueChanged<T> onChanged,
  ) => InputDecorator(
    decoration: InputDecoration(labelText: label),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<T>(
        key: ValueKey(key),
        value: value,
        isExpanded: true,
        items: [
          for (final option in values)
            DropdownMenuItem(value: option, child: Text(name(option))),
        ],
        onChanged: _saving
            ? null
            : (option) {
                if (option != null) onChanged(option);
              },
      ),
    ),
  );

  Widget _action(IconData icon, String tooltip, VoidCallback? onPressed) =>
      IconButton(
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        visualDensity: VisualDensity.standard,
        icon: Icon(icon),
        tooltip: tooltip,
        onPressed: _saving ? null : onPressed,
      );
}
