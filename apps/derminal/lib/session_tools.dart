import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'app_state.dart';
import 'motion.dart';
import 'protocol.dart';
import 'session_names.dart';
import 'theme.dart';
import 'theme_editor.dart';

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await appDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

class _SessionLabelDialog extends StatefulWidget {
  const _SessionLabelDialog({required this.group, required this.starting});
  final bool group;
  final String starting;

  @override
  State<_SessionLabelDialog> createState() => _SessionLabelDialogState();
}

class _SessionLabelDialogState extends State<_SessionLabelDialog> {
  late final _editor = TextEditingController(text: widget.starting);
  int get _limit => widget.group ? 128 : 256;

  void _submit() {
    final value = _editor.text.trim();
    if ((widget.group || value.isNotEmpty) && value.length <= _limit) {
      Navigator.pop(context, value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.group ? 'Project group' : 'Session name';
    return AlertDialog(
      title: Text(label),
      content: TextField(
        controller: _editor,
        autofocus: true,
        maxLength: _limit,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(labelText: label),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Save')),
      ],
    );
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }
}

enum _Start { powerShell, folder, resume }

Future<void> newSession(BuildContext context, AppState app) async {
  if (!app.canWrite || app.locked) return;
  final labels = GlobalKey<FormState>();
  String? title;
  String? group;
  final choice = await appDialog<_Start>(
    context: context,
    builder: (dialog) => ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final shell = app.hostSupports('powershell_claude');
        final enabled = app.canWrite && !app.locked;
        final gap = DerminalTheme.of(context).layout.spacing;
        void start(_Start mode) {
          if (labels.currentState!.validate()) Navigator.pop(dialog, mode);
        }

        Widget field(String name, int limit, ValueChanged<String?> change) =>
            TextFormField(
              enabled: enabled,
              maxLength: limit,
              decoration: InputDecoration(
                labelText: '$name, optional',
                counterText: '',
              ),
              onChanged: (value) => change(text(value.trim())),
              validator: (value) => (value?.trim().length ?? 0) > limit
                  ? 'Use a shorter ${name.toLowerCase()}.'
                  : null,
            );
        return SimpleDialog(
          title: const Text('New session'),
          insetPadding: EdgeInsets.symmetric(horizontal: gap * 2, vertical: 16),
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, gap / 2, 16, gap),
              child: SizedBox(
                width: 340,
                child: Form(
                  key: labels,
                  child: Column(
                    children: [
                      field('Title', 256, (value) => title = value),
                      SizedBox(height: gap),
                      field('Group', 128, (value) => group = value),
                    ],
                  ),
                ),
              ),
            ),
            if (shell)
              ListTile(
                autofocus: true,
                enabled: enabled,
                leading: const Icon(Icons.terminal),
                title: const Text('PowerShell + Claude'),
                subtitle: const Text('Run Claude in your Windows home folder.'),
                onTap: () => start(_Start.powerShell),
              ),
            ListTile(
              autofocus: !shell,
              enabled: enabled,
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Claude in folder…'),
              onTap: () => start(_Start.folder),
            ),
            ListTile(
              enabled: enabled,
              leading: const Icon(Icons.history),
              title: const Text('Resume conversation…'),
              onTap: () => Navigator.pop(dialog, _Start.resume),
            ),
          ],
        );
      },
    ),
  );
  if (!context.mounted || !app.canWrite || app.locked || choice == null) return;
  if (choice == _Start.powerShell) {
    app.createPowerShellClaude(title: title, group: group);
    return;
  }
  if (choice == _Start.resume) {
    await showDiscovery(context, app);
    return;
  }
  final String? directory;
  if (app.desktop) {
    final notice = Motion.native(context, Motion.snackbarStyle);
    try {
      directory = await getDirectoryPath(
        confirmButtonText: 'Start session here',
      );
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('DERMINAL could not open the folder picker.'),
          ),
          snackBarAnimationStyle: notice,
        );
      }
      return;
    }
  } else {
    directory = await appDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Choose a project folder'),
        content: SizedBox(
          width: 400,
          child: ListenableBuilder(
            listenable: app,
            builder: (_, _) {
              if (!app.canWrite) {
                return const Text(
                  'You need a connection and write access to start a session.',
                );
              }
              if (app.approvedDirs.isEmpty) {
                return const Text(
                  'The host has no approved folders. On your PC, add one in Settings under "Approved remote folders".',
                );
              }
              return ListView(
                shrinkWrap: true,
                children: [
                  for (final path in app.approvedDirs)
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(folderName(path)),
                      subtitle: Text(path),
                      onTap: () => Navigator.pop(dialog, path),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }
  if (directory != null &&
      app.canWrite &&
      !app.locked &&
      (app.desktop || app.approvedDirs.contains(directory))) {
    app.requestSession('create', {
      'cwd': directory,
      'title': ?title,
      'group': ?group,
    });
  }
}

Future<void> closeSession(
  BuildContext context,
  AppState app,
  Session session,
) async {
  if (!app.canWrite) return;
  final force = session.status.needsCloseConfirmation;
  if (force &&
      !await confirmAction(
        context,
        'Close active session?',
        'Closing ${session.title} (${session.status.label.toLowerCase()}) stops its terminal.',
        'Close session',
      )) {
    return;
  }
  if (app.canWrite) app.request('close', {'sid': session.sid, 'force': force});
}

Future<void> editSession(
  BuildContext context,
  AppState app,
  Session session, {
  required bool group,
}) async {
  if (!app.canWrite) return;
  final value = await appDialog<String>(
    context: context,
    builder: (_) => _SessionLabelDialog(
      group: group,
      starting: group ? session.group ?? '' : session.title,
    ),
  );
  if (value != null && app.canWrite) {
    app.request(group ? 'set_group' : 'rename', {
      'sid': session.sid,
      'value': value,
    });
  }
}

String _pathKey(String path) =>
    path.replaceAll('/', '\\').replaceFirst(RegExp(r'\\+$'), '').toLowerCase();

bool canResumeSession(AppState app, Session session) =>
    (session.kind != SessionKind.powershell ||
        app.hostSupports('powershell_resume')) &&
    canResume(app, session.claudeSessionId, session.cwd);

bool canResume(AppState app, String? id, String? cwd) {
  if (!app.canWrite || app.locked || id == null || cwd == null) return false;
  final conversation = id.toLowerCase();
  if (app.sessions.values.any(
        (s) =>
            s.claudeSessionId?.toLowerCase() == conversation &&
            s.status.isLive &&
            !(s.kind == SessionKind.powershell &&
                s.status == SessionStatus.running &&
                s.activity == SessionActivity.powershell),
      ) ||
      app.external.any(
        (s) => text(s['sessionId'])?.toLowerCase() == conversation,
      )) {
    return false;
  }
  if (app.desktop) return true;
  final directory = _pathKey(cwd);
  if (directory.split('\\').contains('..')) return false;
  return app.approvedDirs.any((path) {
    final root = _pathKey(path);
    return directory == root || directory.startsWith('$root\\');
  });
}

void resumeSession(AppState app, Session session) {
  final current = app.sessions[session.sid];
  if (current == null || !canResumeSession(app, current)) return;
  app.requestSession('resume', {
    'claudeSessionId': current.claudeSessionId,
    'cwd': current.cwd,
    if (current.kind == SessionKind.powershell) 'mode': 'powershellClaude',
  });
}

Future<void> _saveOutput(BuildContext context, AppState app, String sid) async {
  final handle = app.terminalFor(sid);
  if (handle == null) return;
  final notice = Motion.native(context, Motion.snackbarStyle);
  try {
    final location = await getSaveLocation(
      suggestedName: 'derminal-output.txt',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Text', extensions: ['txt']),
      ],
    );
    if (location == null ||
        !context.mounted ||
        app.locked ||
        !identical(handle, app.terminalFor(sid))) {
      return;
    }
    final terminal = handle.terminal;
    final output = terminal.mainBuffer.getText();
    await File(location.path).writeAsString(
      terminal.isUsingAltBuffer
          ? '$output\n--- Alternate screen ---\n${terminal.altBuffer.getText()}'
          : output,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('DERMINAL saved output.')),
      snackBarAnimationStyle: notice,
    );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('DERMINAL could not save the output.')),
      snackBarAnimationStyle: notice,
    );
  }
}

enum _SessionAction { find, save, paste, rename, group, pin, resume, close }

class SessionActions extends StatelessWidget {
  const SessionActions({
    super.key,
    required this.app,
    required this.session,
    this.onPaste,
    this.onFind,
  });
  final AppState app;
  final Session session;
  final VoidCallback? onPaste;
  final VoidCallback? onFind;

  @override
  Widget build(BuildContext context) => PopupMenuButton<_SessionAction>(
    popUpAnimationStyle: Motion.popupStyle(context),
    tooltip: app.canWrite ? 'Session actions' : 'Output actions',
    enabled: !app.locked && (app.canWrite || app.desktop || onFind != null),
    icon: const Icon(Icons.more_horiz, size: 18),
    padding: EdgeInsets.zero,
    itemBuilder: (_) => [
      if (onFind != null)
        const PopupMenuItem(
          value: _SessionAction.find,
          child: Text('Find in output'),
        ),
      if (app.desktop)
        const PopupMenuItem(
          value: _SessionAction.save,
          child: Text('Save output to file…'),
        ),
      if (app.canWrite) ...[
        if (onPaste != null)
          const PopupMenuItem(
            value: _SessionAction.paste,
            child: Text('Paste'),
          ),
        const PopupMenuItem(
          value: _SessionAction.rename,
          child: Text('Rename'),
        ),
        const PopupMenuItem(
          value: _SessionAction.group,
          child: Text('Change project group'),
        ),
        PopupMenuItem(
          value: _SessionAction.pin,
          child: Text(session.pinned ? 'Unpin' : 'Pin'),
        ),
        if (canResumeSession(app, session))
          const PopupMenuItem(
            value: _SessionAction.resume,
            child: Text('Resume conversation'),
          ),
        const PopupMenuItem(
          value: _SessionAction.close,
          child: Text('Close session'),
        ),
      ],
    ],
    onSelected: (action) {
      final current = app.sessions[session.sid];
      if (!context.mounted || app.locked || current == null) return;
      if (!app.canWrite &&
          action != _SessionAction.find &&
          action != _SessionAction.save) {
        return;
      }
      switch (action) {
        case _SessionAction.find:
          onFind?.call();
        case _SessionAction.save:
          unawaited(_saveOutput(context, app, current.sid));
        case _SessionAction.paste:
          onPaste?.call();
        case _SessionAction.rename:
          unawaited(renameSession(context, app, current));
        case _SessionAction.group:
          unawaited(editSession(context, app, current, group: true));
        case _SessionAction.pin:
          app.request('pin', {'sid': current.sid, 'value': !current.pinned});
        case _SessionAction.resume:
          resumeSession(app, current);
        case _SessionAction.close:
          unawaited(closeSession(context, app, current));
      }
    },
  );
}

class SessionBadge extends StatelessWidget {
  const SessionBadge({super.key, required this.app, required this.session});
  final AppState app;
  final Session session;

  @override
  Widget build(BuildContext context) {
    final c = DerminalTheme.of(context);
    final kind = switch (session.kind) {
      SessionKind.powershell => 'PS',
      SessionKind.resumed => 'Resumed',
      SessionKind.managed => 'Managed',
    };
    final activity =
        app.hostSupports('session_activity') && app.shownStatus(session).isLive
        ? switch (session.activity) {
            SessionActivity.claude => 'Claude',
            SessionActivity.powershell => 'PowerShell',
            SessionActivity.unknown => null,
          }
        : null;
    final name = session.kind == SessionKind.powershell
        ? 'PowerShell + Claude'
        : kind;
    return Tooltip(
      message: '$name session${activity == null ? '' : ', $activity active'}',
      child: Text(
        activity == null ? name : '$kind · $activity',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          height: 1.25,
          fontWeight: FontWeight.w500,
          color: activity == null ? c.muted : c.signal,
        ),
      ),
    );
  }
}

class ClaudeAccountReadout extends StatelessWidget {
  const ClaudeAccountReadout(this.app, {super.key, this.compact = false});
  final AppState app;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = DerminalTheme.of(context);
    final account = app.claudeAccount;
    final status = switch (account.state) {
      ClaudeAccountState.loggedIn => 'Signed in to Claude',
      ClaudeAccountState.loggedOut => 'Signed out of Claude',
      ClaudeAccountState.unknown => 'Claude sign-in status unknown',
    };
    final method = switch (account.method) {
      ClaudeAccountMethod.account => ' with an account',
      ClaudeAccountMethod.apiKey => ' with an API key',
      null => '',
    };
    final signedOut = account.state == ClaudeAccountState.loggedOut;
    const hint = 'Run claude in PowerShell. Enter /login in Claude.';
    final label = '$status$method';
    final summary = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: signedOut ? c.caution : c.muted,
      ),
    );
    if (compact) {
      return Tooltip(message: signedOut ? hint : label, child: summary);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        summary,
        if (signedOut)
          Text(hint, style: TextStyle(fontSize: 12, color: c.muted)),
      ],
    );
  }
}

class FilterField extends StatelessWidget {
  const FilterField({
    super.key,
    required this.label,
    required this.hint,
    required this.controller,
    required this.onChanged,
  });
  final String label;
  final String hint;
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    textInputAction: TextInputAction.search,
    onChanged: (_) => onChanged(),
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: const Icon(Icons.search, size: 19),
      suffixIcon: controller.text.isEmpty
          ? null
          : ToolButton('Clear search', Icons.close, () {
              controller.clear();
              onChanged();
            }, dense: DerminalTheme.of(context).desktop),
    ),
  );
}

enum SessionFilter { running, exited, disconnected }

class SessionList extends StatelessWidget {
  const SessionList({
    super.key,
    required this.app,
    this.filter = '',
    this.lifecycle,
    this.activity,
    this.dense = false,
    this.wrapRow,
  });
  final Widget Function(int, Session, Widget)? wrapRow;
  final AppState app;
  final String filter;
  final SessionFilter? lifecycle;
  final SessionActivity? activity;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final groups = groupSessions(
      app.sessions.values.where((session) {
        if (activity != null && session.activity != activity) return false;
        final status = app.shownStatus(session);
        return switch (lifecycle) {
          null => true,
          SessionFilter.running => status.isLive,
          SessionFilter.exited =>
            !status.isLive && status != SessionStatus.disconnected,
          SessionFilter.disconnected => status == SessionStatus.disconnected,
        };
      }),
      filter,
    );
    final c = DerminalColors.of(context);
    if (groups.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(
            filter.trim().isNotEmpty || lifecycle != null || activity != null
                ? 'No matching sessions'
                : app.gotSessions
                ? 'No sessions'
                : 'Waiting for the host',
            style: TextStyle(color: c.muted),
          ),
        ),
      );
    }
    var index = 0;
    final rows = <Object>[
      for (final group in groups) ...[
        group.label,
        for (final session in group.sessions) (index++, session),
      ],
    ];
    return ListView.builder(
      padding: EdgeInsets.only(bottom: app.desktop ? c.layout.spacing : 80),
      itemCount: rows.length,
      itemBuilder: (_, index) {
        final row = rows[index];
        if (row case (final int position, final Session session)) {
          final child = _SessionRow(app: app, session: session, dense: dense);
          return wrapRow?.call(position, session, child) ?? child;
        }
        return Padding(
          padding: EdgeInsets.fromLTRB(
            c.layout.spacing,
            c.layout.spacing,
            c.layout.spacing,
            4,
          ),
          child: Text(
            row as String,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.muted,
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
          ),
        );
      },
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.app,
    required this.session,
    required this.dense,
  });
  final AppState app;
  final Session session;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = DerminalColors.of(context);
    final selected = app.selected == session.sid;
    final cards = c.layout.sessionListStyle == SessionListStyle.cards;
    final gap = c.layout.spacing;
    final radius = BorderRadius.circular(cards ? c.radius : 0);
    final row = Padding(
      padding: cards
          ? EdgeInsets.symmetric(horizontal: gap / 2, vertical: gap / 4)
          : EdgeInsets.zero,
      child: Material(
        color: selected
            ? Color.alphaBlend(c.signal.withValues(alpha: .1), c.deck)
            : c.deck,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: cards
              ? BorderSide(color: selected ? c.signal : c.rule)
              : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: () => app.select(session.sid),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: dense ? 40 : 48),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: cards ? gap * .75 : gap,
                vertical: cards ? gap * .75 : gap / 3,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      if (session.pinned) ...[
                        Icon(
                          Icons.push_pin,
                          semanticLabel: 'Pinned',
                          size: 14,
                          color: c.muted,
                        ),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: dense ? 13 : 15,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      StatusPill(app.shownStatus(session)),
                    ],
                  ),
                  SessionBadge(app: app, session: session),
                  if (!dense && session.cwd != null)
                    Text(
                      session.cwd!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.muted, fontSize: 12),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (app.desktop) return row; // The sidebar draws its own moving line.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        row,
        if (selected)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 2,
            child: IgnorePointer(
              child: ColoredBox(
                key: const ValueKey('row-signal'),
                color: app.shownStatus(session) == SessionStatus.approval
                    ? c.caution
                    : c.signal,
              ),
            ),
          ),
      ],
    );
  }
}

class SessionDetails extends StatelessWidget {
  const SessionDetails({super.key, required this.app, required this.session});
  final AppState app;
  final Session session;

  @override
  Widget build(BuildContext context) {
    final c = DerminalColors.of(context);
    final started = session.startedAt;
    final ended = session.status.isLive ? DateTime.now() : session.lastActivity;
    final usage = session.usage;
    final duration = ended == null || started == null
        ? null
        : ended.difference(started);
    final controller = session.controller;
    final fields = <(String, String)>[
      if (session.cwd != null) ('Working directory', session.cwd!),
      if (session.claudeSessionId != null)
        ('Claude session ID', session.claudeSessionId!),
      if (session.model != null) ('Model', session.model!),
      if (duration != null && !duration.isNegative)
        ('Runtime', _duration(duration)),
      if (session.lastActivity != null)
        ('Last activity', _time(session.lastActivity!)),
      if (controller != null && app.online)
        (
          'Controller',
          app.controls(session)
              ? 'This device'
              : controller == app.deviceId
              ? 'Another connection on this device'
              : session.controllerName ??
                    app.devices
                        .where(
                          (item) =>
                              (item['deviceId'] ?? item['id']) == controller,
                        )
                        .map((item) => text(item['name'] ?? item['deviceName']))
                        .whereType<String>()
                        .firstOrNull ??
                    controller,
        ),
      if (session.exitCode != null) ('Exit code', '${session.exitCode}'),
      if (usage != null) ...[
        for (final (key, label) in const [
          ('input', 'Input tokens'),
          ('output', 'Output tokens'),
          ('cacheRead', 'Cache read'),
          ('cacheCreate', 'Cache written'),
        ])
          if (number(usage[key]) case final int count) (label, '$count'),
      ],
    ];
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.all(13),
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Mute notifications'),
          value: app.isMuted(session.sid),
          onChanged: app.sessions.containsKey(session.sid)
              ? (value) => app.setMuted(session.sid, value)
              : null,
        ),
        if (fields.isEmpty)
          Text(
            'The host has not sent session details.',
            style: TextStyle(color: c.muted),
          ),
        for (final (label, value) in fields)
          Padding(
            padding: const EdgeInsets.only(bottom: 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(color: c.muted, fontSize: 12)),
                const SizedBox(height: 3),
                if (label == 'Runtime' &&
                    session.status.isLive &&
                    started != null)
                  StreamBuilder<int>(
                    stream: Stream.periodic(
                      const Duration(seconds: 1),
                      (tick) => tick,
                    ),
                    builder: (context, _) => SelectableText(
                      _duration(DateTime.now().difference(started)),
                      style: const TextStyle(fontSize: 13),
                    ),
                  )
                else
                  SelectableText(value, style: const TextStyle(fontSize: 13)),
              ],
            ),
          ),
      ],
    );
  }
}

String _duration(Duration time) {
  final s = time.inSeconds;
  if (s >= 3600) return '${time.inHours}h ${(s ~/ 60) % 60}m';
  if (s >= 60) return '${time.inMinutes}m ${s % 60}s';
  return '${s}s';
}

String _time(DateTime stamp) {
  final local = stamp.toLocal();
  final ymd =
      '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  final hm =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  return '$ymd $hm';
}

Future<void> showDiscovery(BuildContext context, AppState app) async {
  app.refreshDiscovery();
  try {
    await appDialog<void>(
      context: context,
      builder: (_) => _PanelDialog(
        title: 'Discovered sessions',
        width: 620,
        child: ListenableBuilder(
          listenable: app,
          builder: (context, child) => DiscoveryPanel(app: app),
        ),
      ),
    );
  } finally {
    app.refreshDiscovery(open: false);
  }
}

// Diff host identities, not list positions or filtered rows. Scrolling a lazy
// list or clearing a filter must not replay an entrance on an existing row.
class _IncomingRows {
  Set<Object>? _previous;
  Set<Object> _added = const {};

  void update(Iterable<Object> ids) {
    final current = ids.toSet();
    final old = _previous;
    _added = old == null ? const {} : current.difference(old);
    _previous = current;
    if (_added.isNotEmpty) {
      // Unbuilt rows should appear immediately when scrolled into view later.
      WidgetsBinding.instance.addPostFrameCallback((_) => _added = const {});
    }
  }

  Widget row(Object id, Widget child) => TweenAnimationBuilder<double>(
    key: ValueKey(id),
    duration: Motion.fade,
    curve: Curves.ease,
    tween: Tween(begin: _added.contains(id) ? 0 : 1, end: 1),
    child: child,
    builder: (_, opacity, child) => Opacity(opacity: opacity, child: child),
  );
}

class DiscoveryPanel extends StatefulWidget {
  const DiscoveryPanel({super.key, required this.app});
  final AppState app;

  @override
  State<DiscoveryPanel> createState() => _DiscoveryPanelState();
}

class _DiscoveryPanelState extends State<DiscoveryPanel> {
  final _incoming = _IncomingRows();
  Object _foundId(Json row, bool saved) => (
    saved,
    row['claudeSessionId'] ??
        row['sessionId'] ??
        row['id'] ??
        (_name(row), row['cwd']),
  );
  AppState get app => widget.app;
  final _filter = TextEditingController();

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  String? _name(Json entry) => text(
    entry['title'] ??
        entry['name'] ??
        entry['prompt'] ??
        entry['firstPrompt'] ??
        entry['firstUserPrompt'],
  );

  String? _date(Json entry) {
    final time = timestamp(entry['mtime']);
    return time == null ? null : _time(time);
  }

  @override
  Widget build(BuildContext context) {
    final query = _filter.text.trim().toLowerCase();
    final saved = app.resumable
        .where(
          (entry) =>
              query.isEmpty ||
              [
                _name(entry),
                text(entry['prompt']),
                text(entry['cwd']),
                _date(entry),
              ].whereType<String>().any(
                (field) => field.toLowerCase().contains(query),
              ),
        )
        .toList();
    final live = app.sessions.values
        .where((s) => app.shownStatus(s).isLive)
        .toList();
    final disconnected = app.sessions.values
        .where((s) => app.shownStatus(s) == SessionStatus.disconnected)
        .toList();
    _incoming.update([
      ...app.sessions.keys,
      for (final row in app.external) _foundId(row, false),
      for (final row in app.resumable) _foundId(row, true),
    ]);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 3, 5, 3),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  !app.online
                      ? 'Connect to the host to refresh the session list.'
                      : !app.discoveryLoaded
                      ? 'DERMINAL is loading the session list.'
                      : 'Your Windows host reported these sessions.',
                ),
              ),
              ToolButton(
                'Refresh discovered sessions',
                Icons.refresh,
                app.online ? app.refreshDiscovery : null,
                dense: app.desktop,
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverList.list(
                children: [_discoveryLabel(context, 'Live DERMINAL sessions')],
              ),
              SliverList.builder(
                itemCount: live.length,
                itemBuilder: (_, index) {
                  final session = live[index];
                  return _incoming.row(
                    session.sid,
                    ListTile(
                      title: Text(session.title),
                      subtitle: session.cwd == null ? null : Text(session.cwd!),
                      trailing: StatusPill(session.status),
                      onTap: () => _openDiscovered(context, app, session.sid),
                    ),
                  );
                },
              ),
              SliverList.list(
                children: [
                  if (live.isEmpty)
                    const _NoEntries('DERMINAL has no live sessions.'),
                  _discoveryLabel(
                    context,
                    'Live external sessions (cannot attach here)',
                  ),
                ],
              ),
              SliverList.builder(
                itemCount: app.external.length,
                itemBuilder: (_, index) =>
                    _found(app.external[index], resume: false),
              ),
              SliverList.list(
                children: [
                  if (app.external.isEmpty && app.discoveryLoaded)
                    const _NoEntries(
                      'The host found no live external sessions.',
                    ),
                  _discoveryLabel(context, 'Saved conversations'),
                  if (app.resumable.isNotEmpty || query.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.all(
                        DerminalTheme.of(context).layout.spacing,
                      ),
                      child: FilterField(
                        label: 'Search conversations',
                        hint: 'Title, folder or date',
                        controller: _filter,
                        onChanged: () => setState(() {}),
                      ),
                    ),
                ],
              ),
              SliverList.builder(
                itemCount: saved.length,
                itemBuilder: (_, index) => _found(saved[index], resume: true),
              ),
              SliverList.list(
                children: [
                  if (saved.isEmpty && app.resumable.isNotEmpty)
                    const _NoEntries('No matching conversations'),
                  if (app.resumable.isEmpty && app.discoveryLoaded)
                    const _NoEntries(
                      'The host found no saved conversations to resume.',
                    ),
                  _discoveryLabel(context, 'Disconnected sessions'),
                ],
              ),
              SliverList.builder(
                itemCount: disconnected.length,
                itemBuilder: (_, index) {
                  final session = disconnected[index];
                  return _incoming.row(
                    session.sid,
                    ListTile(
                      title: Text(session.title),
                      subtitle: session.cwd == null ? null : Text(session.cwd!),
                      trailing: canResumeSession(app, session)
                          ? TextButton(
                              onPressed: () {
                                resumeSession(app, session);
                                Navigator.pop(context);
                              },
                              child: const Text('Resume'),
                            )
                          : null,
                      onTap: () => _openDiscovered(context, app, session.sid),
                    ),
                  );
                },
              ),
              SliverList.list(
                children: [
                  if (disconnected.isEmpty)
                    const _NoEntries('No sessions are disconnected.'),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _openDiscovered(BuildContext context, AppState app, String sid) {
    app.select(sid);
    Navigator.pop(context);
  }

  Widget _found(Json entry, {required bool resume}) {
    final id = text(
      entry['claudeSessionId'] ?? entry['sessionId'] ?? entry['id'],
    );
    final cwd = text(entry['cwd']);
    final name = _name(entry) ?? id ?? folderName(cwd);
    final meta = [
      ?cwd,
      if (resume) ?_date(entry),
      if (text(entry['status']) case final String status) status,
    ];
    return _incoming.row(
      _foundId(entry, resume),
      Builder(
        builder: (context) => ListTile(
          title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: meta.isEmpty
              ? null
              : Text(
                  meta.join('\n'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: resume && canResume(app, id, cwd)
              ? TextButton(
                  onPressed: () {
                    if (!canResume(app, id, cwd)) return;
                    app.requestSession('resume', {
                      'claudeSessionId': id,
                      'cwd': cwd,
                    });
                    Navigator.pop(context);
                  },
                  child: const Text('Resume'),
                )
              : null,
        ),
      ),
    );
  }
}

Widget _discoveryLabel(BuildContext context, String label) => Padding(
  padding: const EdgeInsets.fromLTRB(15, 13, 13, 3),
  child: Text(
    label,
    style: TextStyle(
      color: DerminalColors.of(context).muted,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    ),
  ),
);

class _NoEntries extends StatelessWidget {
  const _NoEntries(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(15, 4, 15, 9),
    child: Text(
      message,
      style: TextStyle(color: DerminalColors.of(context).muted),
    ),
  );
}

Future<void> showDetails(BuildContext context, AppState app, Session session) =>
    appDialog<void>(
      context: context,
      builder: (_) => _PanelDialog(
        title: 'Session details',
        width: 430,
        child: ListenableBuilder(
          listenable: app,
          builder: (context, child) => SessionDetails(
            app: app,
            session: app.sessions[session.sid] ?? session,
          ),
        ),
      ),
    );

Future<void> showSettings(BuildContext context, AppState app) {
  if (app.desktop) {
    app.request('settings_get');
    app.request('devices');
    app.loadAudit();
  }
  return appDialog<void>(
    context: context,
    builder: (_) => _PanelDialog(
      title: 'Settings',
      width: 560,
      child: ListenableBuilder(
        listenable: app,
        builder: (context, child) => _Settings(app: app),
      ),
    ),
  );
}

class _FontSlider extends StatefulWidget {
  const _FontSlider({required this.app});
  final AppState app;

  @override
  State<_FontSlider> createState() => _FontSliderState();
}

class _FontSliderState extends State<_FontSlider> {
  double? _preview;

  @override
  Widget build(BuildContext context) {
    final value = _preview ?? widget.app.fontSize;
    return Column(
      children: [
        ListTile(
          title: const Text('Terminal font size'),
          trailing: Text('${value.round()} pt'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: Slider(
            value: value,
            min: 9,
            max: 28,
            divisions: 19,
            label: '${value.round()}',
            onChanged: (size) => setState(() => _preview = size),
            onChangeEnd: (size) {
              setState(() => _preview = null);
              widget.app.setFont(size);
            },
          ),
        ),
      ],
    );
  }
}

class _Settings extends StatefulWidget {
  const _Settings({required this.app});
  final AppState app;

  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsTabs extends TabController {
  _SettingsTabs({required super.vsync})
    : super(length: 3, animationDuration: Motion.tab);
  bool reduced = false;
  Key? contentKey;

  @override
  void animateTo(int value, {Duration? duration, Curve curve = Curves.ease}) {
    final keyboard = Motion.fromKeyboard;
    // A zero duration alone would still reverse an outgoing switcher child.
    if (keyboard && value != index) contentKey = UniqueKey();
    super.animateTo(
      value,
      duration: keyboard || reduced ? Duration.zero : Motion.tab,
      curve: Motion.inOut,
    );
  }
}

class _SettingsState extends State<_Settings>
    with SingleTickerProviderStateMixin {
  AppState get app => widget.app;
  late final _tabs = _SettingsTabs(vsync: this);
  final _pairedRows = _IncomingRows();

  @override
  void dispose() {
    if (app.desktop) _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ListView(
      children: [
        ListTile(
          title: const Text('Appearance'),
          subtitle: Text(
            app.themeSpec.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push<void>(
            EditorPageRoute(
              desktop: app.desktop,
              builder: (_) => ThemeEditorPage(app: app),
            ),
          ),
        ),
        if (app.desktop && app.hostSupports('claude_account'))
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: DerminalTheme.of(context).layout.spacing,
            ),
            child: ClaudeAccountReadout(app),
          ),
        _FontSlider(app: app),
        ListTile(
          title: const Text('Terminal scrollback'),
          subtitle: const Text(
            'Choose how many lines the app keeps per terminal.',
          ),
          trailing: DropdownButton<int>(
            value: app.scrollback,
            onChanged: (v) {
              if (v != null) app.setScrollback(v);
            },
            items: [
              for (final value in {
                1000,
                5000,
                10000,
                25000,
                50000,
                app.scrollback,
              }.toList()..sort())
                DropdownMenuItem(value: value, child: Text('$value')),
            ],
          ),
        ),
        const Divider(),
        if (app.desktop) ...[
          SwitchListTile(
            title: const Text('Start host at login'),
            subtitle: const Text(
              'The host keeps running when you quit the app.',
            ),
            value: app.atLogin ?? false,
            onChanged: app.online && app.atLogin != null
                ? (value) => _setting('startup', value)
                : null,
          ),
          if (app.hostScrollback case final int bytes)
            ListTile(
              title: const Text('Host replay buffer'),
              subtitle: const Text(
                'Choose how much output the host keeps per session.',
              ),
              trailing: DropdownButton<int>(
                value: bytes,
                onChanged: app.online
                    ? (v) {
                        if (v != null) _setting('scrollbackBytes', v);
                      }
                    : null,
                items: [
                  for (final mb in {
                    1 << 20,
                    4 << 20,
                    8 << 20,
                    16 << 20,
                    bytes,
                  }.toList()..sort())
                    DropdownMenuItem(
                      value: mb,
                      child: Text('${(mb / (1 << 20)).toStringAsFixed(1)} MiB'),
                    ),
                ],
              ),
            ),
          ListTile(
            title: const Text('Approved remote folders'),
            subtitle: const Text(
              'Paired devices with write access can start sessions in these folders.',
            ),
            trailing: ToolButton(
              'Add approved folder',
              Icons.create_new_folder_outlined,
              app.online ? () => _addDirectory(context) : null,
              dense: true,
            ),
          ),
          for (final path in app.approvedDirs)
            ListTile(
              dense: true,
              title: Text(path),
              trailing: ToolButton(
                'Remove approved folder',
                Icons.remove_circle_outline,
                app.online
                    ? () => _setting(
                        'approvedDirs',
                        app.approvedDirs.where((item) => item != path).toList(),
                      )
                    : null,
                dense: true,
              ),
            ),
        ] else ...[
          SwitchListTile(
            title: const Text('App lock'),
            subtitle: const Text('Use screen lock. Block screenshots.'),
            value: app.useBiometrics,
            onChanged: app.setBiometrics,
          ),
          SwitchListTile(
            title: const Text('Session notifications'),
            subtitle: const Text(
              'Get alerts when another session needs input or approval, finishes or exits with an error. Alerts need a live connection.',
            ),
            value: app.notifyTransitions,
            onChanged: app.setNotifications,
          ),
          SwitchListTile(
            title: const Text('Stay connected'),
            subtitle: Text(
              app.stayConnected && !app.stayConnectedStarted
                  ? 'Waiting for a connection while DERMINAL is open.'
                  : !app.stayConnected && (!app.paired || !app.online)
                  ? 'Connect to a paired PC to turn this on.'
                  : 'Try to keep the connection open in the background. Shows an ongoing notification and uses more battery.',
            ),
            value: app.stayConnected,
            onChanged: app.stayConnected || (app.paired && app.online)
                ? app.setStayConnected
                : null,
          ),
          if (app.paired)
            ListTile(
              title: Text(app.hostName ?? 'Paired Windows host'),
              subtitle: const Text('Remove the saved host from this device.'),
              trailing: TextButton(
                onPressed: () async {
                  if (await confirmAction(
                    context,
                    'Forget host?',
                    'To reconnect, pair this device again from DERMINAL on your PC.',
                    'Forget host',
                  )) {
                    if (context.mounted) Navigator.pop(context);
                    await app.forgetHost();
                  }
                },
                child: const Text('Forget'),
              ),
            ),
        ],
      ],
    );
    if (!app.desktop) return prefs;
    _tabs.reduced = Motion.reduced(context);
    _pairedRows.update(
      app.devices
          .map((d) => text(d['deviceId'] ?? d['id']))
          .whereType<String>(),
    );
    return Column(
      children: [
        TabBar(
          controller: _tabs,
          indicatorAnimation: TabIndicatorAnimation.linear,
          tabs: const [
            Tab(text: 'Preferences'),
            Tab(text: 'Devices'),
            Tab(text: 'Audit log'),
          ],
        ),
        const Divider(),
        Expanded(
          child: ListenableBuilder(
            listenable: _tabs,
            builder: (context, _) => AnimatedSwitcher(
              key: _tabs.contentKey,
              duration: Motion.viewFade,
              switchInCurve: Curves.ease,
              switchOutCurve: Curves.ease,
              layoutBuilder: (current, outgoing) => Stack(
                fit: StackFit.expand,
                children: [
                  for (final page in [...outgoing, ?current])
                    ExcludeFocus(
                      key: page.key,
                      excluding: page != current,
                      child: IgnorePointer(
                        ignoring: page != current,
                        child: page,
                      ),
                    ),
                ],
              ),
              child: KeyedSubtree(
                key: ValueKey(_tabs.index),
                child: switch (_tabs.index) {
                  0 => prefs,
                  1 => _devices(context),
                  _ => _AuditLog(app: app),
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _setting(String key, Object value) {
    app.request('settings_set', {key: value});
    app.request('settings_get');
  }

  Future<void> _addDirectory(BuildContext context) async {
    final notice = Motion.native(context, Motion.snackbarStyle);
    try {
      final path = await getDirectoryPath(confirmButtonText: 'Approve folder');
      if (path != null &&
          !app.approvedDirs.any(
            (current) => _pathKey(current) == _pathKey(path),
          )) {
        _setting('approvedDirs', [...app.approvedDirs, path]);
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('DERMINAL could not open the folder picker.'),
          ),
          snackBarAnimationStyle: notice,
        );
      }
    }
  }

  Widget _devices(BuildContext context) => ListView(
    children: [
      ListTile(
        title: const Text('Paired devices'),
        trailing: ToolButton(
          'Refresh devices',
          Icons.refresh,
          app.online ? () => app.request('devices') : null,
          dense: true,
        ),
      ),
      if (app.devices.isEmpty)
        _NoEntries(
          app.devicesLoaded
              ? 'The host has no paired devices.'
              : 'The host has not sent the device list.',
        ),
      for (final device in app.devices)
        if (text(device['deviceId'] ?? device['id']) case final String id)
          _pairedRows.row(
            id,
            Column(
              children: [
                const Divider(),
                ListTile(
                  title: Text(
                    text(device['deviceName'] ?? device['name']) ?? id,
                  ),
                  subtitle: text(device['platform']) == null
                      ? null
                      : Text(text(device['platform'])!),
                  trailing: TextButton(
                    onPressed: app.online
                        ? () async {
                            if (await confirmAction(
                              context,
                              'Revoke device access?',
                              'This device will disconnect. Pair it again to restore access.',
                              'Revoke',
                            )) {
                              app.request('revoke', {'deviceId': id});
                              app.request('devices');
                            }
                          }
                        : null,
                    child: const Text('Revoke'),
                  ),
                ),
                SwitchListTile(
                  title: const Text('Read-only access'),
                  value: device['readOnly'] == true,
                  onChanged: app.online
                      ? (value) {
                          app.request('set_readonly', {
                            'deviceId': id,
                            'value': value,
                          });
                          app.request('devices');
                        }
                      : null,
                ),
              ],
            ),
          ),
    ],
  );
}

class _AuditLog extends StatefulWidget {
  const _AuditLog({required this.app});
  final AppState app;

  @override
  State<_AuditLog> createState() => _AuditLogState();
}

class _AuditLogState extends State<_AuditLog> {
  final _incoming = _IncomingRows();
  Object _identity(Json row) =>
      row['id'] ??
      row['seq'] ??
      (
        row['timestamp'] ?? row['at'] ?? row['createdAt'],
        _eventLabel(row),
        row['details'],
        row['deviceId'],
        row['sid'],
      );
  final _filter = TextEditingController();
  String? _event;
  String? _client;
  String? _session;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  String _eventLabel(Json record) =>
      text(record['action'] ?? record['event'] ?? record['type'])
          ?.replaceAll('_', ' ') ??
      'Host event';

  String _details(Json record) => [
    if (timestamp(record['timestamp'] ?? record['at'] ?? record['createdAt'])
        case final DateTime time)
      _time(time),
    ?text(record['details'] ?? record['detail']),
    ?text(record['deviceId']),
    ?text(record['sid']),
    ?text(record['ip']),
  ].join('  ');

  Widget _choices(
    String label,
    String? selected,
    Iterable<String?> values,
    ValueChanged<String?> change,
  ) {
    final options = values.whereType<String>().toSet().toList()..sort();
    if (selected != null && !options.contains(selected)) options.add(selected);
    return Expanded(
      child: Tooltip(
        message: selected == null ? label : '$label, $selected',
        child: DropdownButton<String>(
          isExpanded: true,
          borderRadius: BorderRadius.circular(DerminalTheme.of(context).radius),
          value: selected ?? '',
          items: [
            DropdownMenuItem(
              value: '',
              child: Text(label, overflow: TextOverflow.ellipsis),
            ),
            for (final option in options)
              DropdownMenuItem(
                value: option,
                child: Text(
                  option,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (value) => setState(() => change(text(value))),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final gap = DerminalTheme.of(context).layout.spacing;
    final query = _filter.text.trim().toLowerCase();
    _incoming.update(app.audit.map(_identity));
    final records = app.audit
        .where(
          (record) =>
              (_event == null || _eventLabel(record) == _event) &&
              (_client == null || record['deviceId'] == _client) &&
              (_session == null || record['sid'] == _session) &&
              (query.isEmpty ||
                  '${_eventLabel(record)} ${_details(record)} ${record['event'] ?? ''}'
                      .toLowerCase()
                      .contains(query)),
        )
        .toList();
    return CustomScrollView(
      slivers: [
        SliverList.list(
          children: [
            ListTile(
              title: const Text('Host activity'),
              trailing: ToolButton(
                'Refresh audit log',
                Icons.refresh,
                app.online ? app.loadAudit : null,
                dense: true,
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gap),
              child: Column(
                children: [
                  FilterField(
                    label: 'Search audit log',
                    hint: 'Event, client, session, date or IP address',
                    controller: _filter,
                    onChanged: () => setState(() {}),
                  ),
                  Row(
                    children: [
                      _choices(
                        'All events',
                        _event,
                        app.audit.map(_eventLabel),
                        (v) => _event = v,
                      ),
                      SizedBox(width: gap),
                      _choices(
                        'All clients',
                        _client,
                        app.audit.map((r) => text(r['deviceId'])),
                        (v) => _client = v,
                      ),
                      SizedBox(width: gap),
                      _choices(
                        'All sessions',
                        _session,
                        app.audit.map((r) => text(r['sid'])),
                        (v) => _session = v,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (records.isEmpty && app.audit.isNotEmpty)
              const _NoEntries('No matching events'),
            if (app.audit.isEmpty)
              _NoEntries(
                app.auditLoaded
                    ? 'The audit log is empty.'
                    : 'The host has not sent the audit log.',
              ),
          ],
        ),
        SliverList.builder(
          itemCount: records.length,
          itemBuilder: (_, index) {
            final record = records[index];
            return _incoming.row(
              _identity(record),
              ListTile(
                dense: true,
                title: Text(_eventLabel(record)),
                subtitle: Text(_details(record)),
              ),
            );
          },
        ),
        if (app.online && app.hasOlderAudit)
          SliverToBoxAdapter(
            child: TextButton(
              onPressed: () => app.loadAudit(older: true),
              child: const Text('Load older events'),
            ),
          ),
      ],
    );
  }
}

Future<void> showPairing(BuildContext context, AppState app) => appDialog<void>(
  context: context,
  builder: (_) => _PanelDialog(
    title: 'Pair a device',
    width: 490,
    child: _Pairing(app: app),
  ),
);

class _Pairing extends StatefulWidget {
  const _Pairing({required this.app});
  final AppState app;
  @override
  State<_Pairing> createState() => _PairingState();
}

class _PairingState extends State<_Pairing> {
  final _readOnly = <String>{};
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => setState(() {}),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.app,
    builder: (context, child) {
      final app = widget.app;
      final expires =
          app.pairExpires?.difference(DateTime.now()) ?? Duration.zero;
      final uri = app.pairUri;
      final c = DerminalTheme.of(context);
      // Scanners need a light quiet zone and dark, high-contrast modules.
      final qr = contrastRatio(c.paper, c.ink) >= 7 ? c.spec : ThemeSpec.light;
      final light = qr.isDark ? qr.onBackground : qr.background;
      final dark = qr.isDark ? qr.background : qr.onBackground;
      final valid =
          uri != null &&
          expires > Duration.zero &&
          app.online &&
          app.remoteListening != false;
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Connect your PC and device to the same Tailscale network. Tap "Scan QR code" in DERMINAL on your device.',
          ),
          if (app.remoteListening == false)
            const _NoEntries(
              'The host is not accepting Tailscale connections. Connect this PC to Tailscale first.',
            ),
          if (valid) ...[
            const SizedBox(height: 14),
            Center(
              child: QrImageView(
                data: uri,
                size: 236,
                backgroundColor: light,
                eyeStyle: QrEyeStyle(eyeShape: QrEyeShape.square, color: dark),
                dataModuleStyle: QrDataModuleStyle(
                  dataModuleShape: QrDataModuleShape.square,
                  color: dark,
                ),
                semanticsLabel: 'DERMINAL pairing QR code',
                padding: const EdgeInsets.all(13),
              ),
            ),
            const SizedBox(height: 9),
            Center(child: Text('Expires in ${_duration(expires)}')),
          ],
          if (uri != null && !valid)
            const _NoEntries(
              'This pairing code expired or the host disconnected.',
            ),
          const SizedBox(height: 9),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: app.online && app.remoteListening != false
                  ? () => app.request('pair_offer')
                  : null,
              icon: const Icon(Icons.qr_code),
              label: Text(valid ? 'Generate new code' : 'Show QR code'),
            ),
          ),
          if (app.pendingPairs.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Divider(),
            for (final entry in app.pendingPairs.entries) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.phone_android),
                title: Text(
                  text(entry.value['deviceName']) ?? 'Unnamed device',
                ),
                subtitle: Text(
                  [
                    'This device has requested access to the host.',
                    if (text(entry.value['ip']) case final ip?)
                      'IP address: $ip',
                  ].join('\n'),
                ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Read-only access'),
                value: _readOnly.contains(entry.key),
                onChanged: (checked) => setState(
                  () => checked == true
                      ? _readOnly.add(entry.key)
                      : _readOnly.remove(entry.key),
                ),
              ),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => app.decidePair(
                      entry.key,
                      approve: false,
                      readOnly: false,
                    ),
                    child: const Text('Deny'),
                  ),
                  FilledButton(
                    onPressed: () => app.decidePair(
                      entry.key,
                      approve: true,
                      readOnly: _readOnly.contains(entry.key),
                    ),
                    child: const Text('Approve device'),
                  ),
                ],
              ),
            ],
          ],
        ],
      );
    },
  );

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

class _PanelDialog extends StatelessWidget {
  const _PanelDialog({
    required this.title,
    required this.width,
    required this.child,
  });
  final String title;
  final double width;
  final Widget child;

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(14),
    child: SizedBox(
      width: width,
      height: 575,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 4, 5, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                ToolButton(
                  'Close $title',
                  Icons.close,
                  () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          const Divider(),
          Expanded(child: child),
        ],
      ),
    ),
  );
}
