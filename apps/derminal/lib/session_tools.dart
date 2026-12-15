import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'app_state.dart';
import 'protocol.dart';
import 'theme.dart';

Future<bool> confirmAction(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await showDialog<bool>(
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

Future<String?> _ask(
  BuildContext context,
  String label,
  String starting, {
  bool allowEmpty = false,
}) async {
  final editor = TextEditingController(text: starting);
  try {
    return await showDialog<String>(
      context: context,
      builder: (dialog) {
        void submit() {
          final value = editor.text.trim();
          if (allowEmpty || value.isNotEmpty) Navigator.pop(dialog, value);
        }

        return AlertDialog(
          title: Text(label),
          content: TextField(
            controller: editor,
            autofocus: true,
            maxLength: 120,
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(labelText: label),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Save')),
          ],
        );
      },
    );
  } finally {
    editor.dispose();
  }
}

Future<void> newSession(BuildContext context, AppState app) async {
  if (!app.canWrite) return;
  final String? directory;
  if (app.desktop) {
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
        );
      }
      return;
    }
  } else {
    directory = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Choose a project folder'),
        content: SizedBox(
          width: 400,
          child: app.approvedDirs.isEmpty
              ? const Text(
                  'The host has no approved folders. On your PC, add one in Settings under "Approved remote folders".',
                )
              : ListView(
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
  if (directory != null) app.requestSession('create', {'cwd': directory});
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
  final value = await _ask(
    context,
    group ? 'Project group' : 'Session name',
    group ? session.group ?? '' : session.title,
    allowEmpty: group,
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
bool canResume(AppState app, String? id, String? cwd) =>
    app.canWrite &&
    id != null &&
    cwd != null &&
    (app.desktop ||
        app.approvedDirs.any((path) => _pathKey(path) == _pathKey(cwd)));

void resumeSession(AppState app, String? id, String? cwd) {
  if (canResume(app, id, cwd)) {
    app.requestSession('resume', {'claudeSessionId': id, 'cwd': cwd});
  }
}

class SessionList extends StatelessWidget {
  const SessionList({
    super.key,
    required this.app,
    this.filter = '',
    this.dense = false,
  });
  final AppState app;
  final String filter;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final groups = groupSessions(app.sessions.values, filter);
    final c = DerminalColors.of(context);
    if (groups.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(
            filter.trim().isNotEmpty
                ? 'No matching sessions'
                : app.gotSessions
                ? 'No sessions'
                : 'Waiting for the host',
            style: TextStyle(color: c.muted),
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 12),
      children: [
        for (final group in groups) ...[
          Padding(
            padding: EdgeInsets.fromLTRB(dense ? 10 : 16, 12, 9, 4),
            child: Text(
              group.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.muted,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
          for (final session in group.sessions)
            _SessionRow(app: app, session: session, dense: dense),
        ],
      ],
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
    return Material(
      color: selected ? c.signal.withValues(alpha: .08) : Colors.transparent,
      child: ListTile(
        dense: dense,
        selected: selected,
        contentPadding: EdgeInsets.symmetric(horizontal: dense ? 9 : 16),
        leading: session.pinned
            ? Icon(Icons.push_pin, size: 15, color: c.muted)
            : null,
        title: Text(
          session.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: dense ? 13 : 15,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
        subtitle: !dense && session.cwd != null
            ? Text(session.cwd!, maxLines: 1, overflow: TextOverflow.ellipsis)
            : null,
        trailing: StatusPill(app.shownStatus(session)),
        onTap: () => app.select(session.sid),
      ),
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
      if (controller != null)
        (
          'Controller',
          controller == app.deviceId
              ? 'This device'
              : app.devices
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
    await showDialog<void>(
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

class DiscoveryPanel extends StatelessWidget {
  const DiscoveryPanel({super.key, required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final live = app.sessions.values.where((s) => app.shownStatus(s).isLive);
    final disconnected = app.sessions.values.where(
      (s) => app.shownStatus(s) == SessionStatus.disconnected,
    );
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
          child: ListView(
            children: [
              _discoveryLabel(context, 'Live DERMINAL sessions'),
              for (final session in live)
                ListTile(
                  title: Text(session.title),
                  subtitle: session.cwd == null ? null : Text(session.cwd!),
                  trailing: StatusPill(session.status),
                  onTap: () => _openDiscovered(context, app, session.sid),
                ),
              if (live.isEmpty)
                const _NoEntries('DERMINAL has no live sessions.'),
              _discoveryLabel(
                context,
                'Live external sessions (cannot attach here)',
              ),
              for (final entry in app.external) _found(entry, resume: false),
              if (app.external.isEmpty && app.discoveryLoaded)
                const _NoEntries('The host found no live external sessions.'),
              _discoveryLabel(context, 'Saved conversations'),
              for (final entry in app.resumable) _found(entry, resume: true),
              if (app.resumable.isEmpty && app.discoveryLoaded)
                const _NoEntries(
                  'The host found no saved conversations to resume.',
                ),
              _discoveryLabel(context, 'Disconnected sessions'),
              for (final session in disconnected)
                ListTile(
                  title: Text(session.title),
                  subtitle: session.cwd == null ? null : Text(session.cwd!),
                  trailing: canResume(app, session.claudeSessionId, session.cwd)
                      ? TextButton(
                          onPressed: () {
                            resumeSession(
                              app,
                              session.claudeSessionId,
                              session.cwd,
                            );
                            Navigator.pop(context);
                          },
                          child: const Text('Resume'),
                        )
                      : null,
                  onTap: () => _openDiscovered(context, app, session.sid),
                ),
              if (disconnected.isEmpty)
                const _NoEntries('No sessions are disconnected.'),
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
    final name =
        text(
          entry['title'] ??
              entry['name'] ??
              entry['prompt'] ??
              entry['firstPrompt'] ??
              entry['firstUserPrompt'],
        ) ??
        id ??
        folderName(cwd);
    final meta = [
      ?cwd,
      if (text(entry['status']) case final String status) status,
    ];
    return Builder(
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
                  resumeSession(app, id, cwd);
                  Navigator.pop(context);
                },
                child: const Text('Resume'),
              )
            : null,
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
    showDialog<void>(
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
    app.request('audit', {'limit': 150});
  }
  return showDialog<void>(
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

class _Settings extends StatelessWidget {
  const _Settings({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) {
    final prefs = ListView(
      children: [
        SwitchListTile(
          title: const Text('Dark theme'),
          value: app.dark,
          onChanged: app.setDark,
        ),
        ListTile(
          title: const Text('Terminal font size'),
          trailing: Text('${app.fontSize.round()} pt'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: Slider(
            value: app.fontSize,
            min: 9,
            max: 28,
            divisions: 19,
            label: '${app.fontSize.round()}',
            onChanged: app.setFont,
          ),
        ),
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
            title: const Text('Biometric lock'),
            subtitle: const Text('Lock DERMINAL when you leave the app.'),
            value: app.useBiometrics,
            onChanged: app.setBiometrics,
          ),
          SwitchListTile(
            title: const Text('Session notifications'),
            subtitle: const Text(
              'While connected, this device alerts you when a session needs approval or input.',
            ),
            value: app.notifyTransitions,
            onChanged: app.setNotifications,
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
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'Preferences'),
              Tab(text: 'Devices'),
              Tab(text: 'Audit log'),
            ],
          ),
          const Divider(),
          Expanded(
            child: TabBarView(
              children: [prefs, _devices(context), _audit(context)],
            ),
          ),
        ],
      ),
    );
  }

  void _setting(String key, Object value) {
    app.request('settings_set', {key: value});
    app.request('settings_get');
  }

  Future<void> _addDirectory(BuildContext context) async {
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
        if (text(device['deviceId'] ?? device['id']) case final String id) ...[
          const Divider(),
          ListTile(
            title: Text(text(device['deviceName'] ?? device['name']) ?? id),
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
    ],
  );

  Widget _audit(BuildContext context) => ListView(
    children: [
      ListTile(
        title: const Text('Host activity'),
        trailing: ToolButton(
          'Refresh audit log',
          Icons.refresh,
          app.online ? () => app.request('audit', {'limit': 150}) : null,
          dense: true,
        ),
      ),
      if (app.audit.isEmpty)
        _NoEntries(
          app.auditLoaded
              ? 'The audit log is empty.'
              : 'The host has not sent the audit log.',
        ),
      for (final record in app.audit)
        ListTile(
          dense: true,
          title: Text(
            text(record['action'] ?? record['event'] ?? record['type'])
                    ?.replaceAll('_', ' ') ??
                'Host event',
          ),
          subtitle: Text(
            [
              if (timestamp(
                    record['timestamp'] ?? record['at'] ?? record['createdAt'],
                  )
                  case final DateTime time)
                _time(time),
              if (text(
                    record['details'] ?? record['detail'] ?? record['deviceId'],
                  )
                  case final String detail)
                detail,
            ].join('  '),
          ),
        ),
    ],
  );
}

Future<void> showPairing(BuildContext context, AppState app) =>
    showDialog<void>(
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
      final valid = uri != null && expires > Duration.zero && app.online;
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
                backgroundColor: Colors.white,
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
                subtitle: const Text(
                  'This device has requested access to the host.',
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
