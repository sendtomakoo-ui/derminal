import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'motion.dart';
import 'protocol.dart';
import 'session_tools.dart';

/// The enum names are the `scope` values of the host's `rename` request.
enum _Scope {
  derminal(
    'Only in DERMINAL',
    'Stays until you change it. Claude keeps its own name.',
  ),
  temporary('Temporary', 'The saved name returns when this session ends.'),
  claude('Everywhere', 'Also renames the conversation in Claude.');

  const _Scope(this.label, this.hint);
  final String label;
  final String hint;
}

Future<void> renameSession(
  BuildContext context,
  AppState app,
  Session session,
) async {
  if (!app.hostSupports('session_names')) {
    return editSession(context, app, session, group: false);
  }
  if (!app.canWrite) return;
  final choice = await appDialog<(_Scope, String)>(
    context: context,
    builder: (_) => _RenameDialog(session),
  );
  if (choice == null || !app.canWrite || app.locked) return;
  final (scope, name) = choice;
  app.request('rename', {
    'sid': session.sid,
    'value': name,
    'scope': scope.name,
  });
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog(this.session);
  final Session session;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  static const _limit = 256;
  late final _editor = TextEditingController(text: widget.session.title);
  late _Scope _scope = widget.session.savedTitle == null
      ? _Scope.derminal
      : _Scope.temporary;

  String get _name => _editor.text.trim();
  bool get _valid => _name.isNotEmpty && _name.length <= _limit;

  void _submit() {
    if (_valid) Navigator.pop(context, (_scope, _name));
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.session.savedTitle;
    return AlertDialog(
      title: const Text('Rename session'),
      scrollable: true,
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _editor,
              autofocus: true,
              maxLength: _limit,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: 'Session name',
                helperText: saved == null ? null : 'Saved name: $saved',
                helperMaxLines: 2,
                errorText: _name.length > _limit ? 'Use a shorter name' : null,
              ),
            ),
            RadioGroup<_Scope>(
              groupValue: _scope,
              onChanged: (scope) => setState(() => _scope = scope!),
              child: Column(
                children: [
                  for (final scope in _Scope.values)
                    if (switch (scope) {
                      _Scope.derminal => true,
                      _Scope.temporary => widget.session.status.isLive,
                      _Scope.claude => widget.session.claudeSessionId != null,
                    })
                      RadioListTile(
                        value: scope,
                        contentPadding: EdgeInsets.zero,
                        title: Text(scope.label),
                        subtitle: Text(scope.hint),
                      ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        if (saved != null)
          TextButton(
            onPressed: () => Navigator.pop(context, (_Scope.temporary, '')),
            child: const Text('Use saved name'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _valid ? _submit : null,
          child: const Text('Save'),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }
}
