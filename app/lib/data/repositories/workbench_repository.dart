import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../host/host_link.dart';
import '../models/herdr_models.dart';
import '../models/machine_profile.dart';
import '../services/herdr_api.dart';

typedef WorkbenchData = Map<String, dynamic>;

List<WorkbenchData> workbenchRows(Object? rows) => [
  if (rows is List)
    for (final row in rows.whereType<Map>()) Map<String, dynamic>.from(row),
];

enum WorkbenchList { issues, projects, workspaces }

class WorkbenchItem {
  const WorkbenchItem(this.kind, this.id, this.title, this.subtitle, {this.redmine});
  final String kind, id, title, subtitle;
  final String? redmine;
  String get target => kind == 'issue' ? 'issue:$redmine:$id' : '$kind:$id';

  static WorkbenchItem? fromRow(WorkbenchList list, WorkbenchData row) {
    if (list == WorkbenchList.issues) {
      final id = row['issue_id'], instance = row['redmine_id'];
      if (id is! String || instance is! String) return null;
      return WorkbenchItem(
        'issue',
        id,
        '#$id  ${row['subject'] ?? id}',
        [instance, row['project'], row['status']].whereType<String>().join(' · '),
        redmine: instance,
      );
    }
    final raw = row['id'];
    if (raw is! String || raw.isEmpty) return null;
    final project = list == WorkbenchList.projects || raw.startsWith('project:');
    final kind = project ? 'project' : 'workspace';
    final id = raw.startsWith('$kind:') ? raw.substring(kind.length + 1) : raw;
    return WorkbenchItem(
      kind,
      id,
      (row['name'] as String?) ?? id,
      [row['project_name'], row['branch_name']].whereType<String>().join(' · '),
    );
  }

  WorkbenchData get cache => {'kind': kind, 'id': id, 'title': title, 'subtitle': subtitle, 'redmine': redmine};
  static WorkbenchItem fromCache(WorkbenchData j) => WorkbenchItem(
    j['kind'] as String,
    j['id'] as String,
    j['title'] as String,
    j['subtitle'] as String,
    redmine: j['redmine'] as String?,
  );
}

class WorkbenchBinding {
  const WorkbenchBinding(this.session, this.workspace, this.tab, this.pane, this.terminal);
  final String session, workspace, tab, pane, terminal;
  static WorkbenchBinding? parse(WorkbenchData j) {
    final parts = [
      for (final k in ['session', 'workspace_id', 'tab_id', 'pane_id', 'terminal_id']) j[k],
    ];
    if (!parts.every((v) => v is String && v.isNotEmpty)) return null;
    return WorkbenchBinding(parts[0], parts[1], parts[2], parts[3], parts[4]);
  }

  bool matches(Pane p) =>
      p.id == pane &&
      p.workspaceId == workspace &&
      p.tabId == tab &&
      p.terminalId == terminal &&
      p.restoreError == null;
  Pane? find(String connectedSession, Snapshot live) =>
      connectedSession == session ? live.panes.where(matches).firstOrNull : null;
}

class WorkbenchCapabilities {
  WorkbenchCapabilities(this.session, this.bindings);
  final String session;
  final Map<String, WorkbenchBinding> bindings;
}

class WorkbenchRepository {
  static const usageRefreshInterval = Duration(minutes: 5);
  WorkbenchRepository(this.profile, this._api, this.online, this.generation);
  final MachineProfile profile;
  final HerdrApi _api;
  final bool Function() online;
  final int Function() generation;
  final Set<String> _opening = {};
  String _key(WorkbenchList list) =>
      'workbench.v1.${jsonEncode([profile.id, profile.username, profile.host, profile.port, profile.session, profile.socketPath, profile.hostKeyFingerprint, list.name])}';

  void _connected(int original) {
    if (!online() || original != generation()) {
      throw const HostException('link_lost', 'Connection changed. Refresh to check the workspace.');
    }
  }

  Future<WorkbenchData> _call(String op, [WorkbenchData args = const {}]) async {
    final original = generation();
    _connected(original);
    final reply = await _api.transport.hostCall('pmgr', op, args, const Duration(seconds: 95));
    _connected(original);
    if (reply case {'ok': true, 'result': final Map result}) return Map<String, dynamic>.from(result);
    if (reply case {'ok': false, 'code': final String code, 'message': final String reason}) {
      throw HostException(code, reason);
    }
    throw const HostException('bad_response', 'Invalid workbench reply.');
  }

  Future<WorkbenchCapabilities> capabilities() async {
    final data = await _call('capabilities');
    if (data['protocol'] != 1 || data['herdr_session'] is! String) {
      throw const HostException('WORKBENCH_UNSUPPORTED', 'Update pmgr on this machine.');
    }
    return WorkbenchCapabilities(data['herdr_session'] as String, {
      for (final row in workbenchRows(data['bindings']))
        if (row['target_id'] is String)
          if (WorkbenchBinding.parse(row) case final WorkbenchBinding binding) row['target_id'] as String: binding,
    });
  }

  Future<List<WorkbenchItem>?> cached(WorkbenchList list) async {
    final data = (await SharedPreferences.getInstance()).getString(_key(list));
    if (data == null) return null;
    try {
      return workbenchRows(jsonDecode(data)).map(WorkbenchItem.fromCache).toList();
    } on Object {
      return null;
    }
  }

  Future<List<WorkbenchItem>> list(WorkbenchList list) async {
    final data = await _call(list.name);
    if (data['items'] is! List) throw const HostException('bad_response', 'Missing workbench list.');
    final items = [for (final row in workbenchRows(data['items'])) ?WorkbenchItem.fromRow(list, row)];
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(list), jsonEncode(items.map((v) => v.cache).toList()));
    return items;
  }

  Future<WorkbenchData> detail(WorkbenchItem item) => _call('issue', {'id': item.id, 'redmine_id': item.redmine});
  Future<WorkbenchData> usage({bool force = false, bool cachedOnly = false}) =>
      _call('usage', {'force': force, 'cached_only': cachedOnly});

  Future<Pane> livePane(Pane shown) async {
    final original = generation();
    _connected(original);
    final live = await _api.snapshot();
    _connected(original);
    for (final p in live.panes) {
      if (p.id == shown.id &&
          p.workspaceId == shown.workspaceId &&
          p.tabId == shown.tabId &&
          p.terminalId == shown.terminalId &&
          p.restoreError == null) {
        return p;
      }
    }
    throw const HostException('changed', 'This pane changed. Refresh the workspace list.');
  }

  Future<Pane> open(WorkbenchItem item, {required bool allowCreate, String? bindProject}) async {
    if (!_opening.add(item.target)) throw const HostException('busy', 'This workspace is already opening.');
    try {
      final original = generation();
      final caps = await capabilities();
      if (caps.session != profile.session) {
        throw HostException(
          'WORKBENCH_SESSION_MISMATCH',
          'Connect to the Herdr session ${caps.session} to open this workspace.',
        );
      }
      final snapshot = await _api.snapshot();
      _connected(original);
      final saved = caps.bindings[item.target];
      final already = saved?.find(profile.session, snapshot);
      if (already == null && saved != null && snapshot.workspace(saved.workspace) != null) {
        throw const HostException('changed', 'The saved pane does not match the live workspace. Check its panes.');
      }
      if (already == null && !allowCreate) {
        throw const HostException('changed', 'This workspace closed. Refresh before creating it.');
      }
      if (bindProject != null) {
        await _call('bind', {'id': item.id, 'redmine_id': item.redmine, 'project_id': bindProject});
      }
      _connected(original);
      if (already != null) return bindProject == null ? already : await livePane(already);
      final target = await _call('open', {
        'kind': item.kind,
        'id': item.id,
        if (item.redmine != null) 'redmine_id': item.redmine,
      });
      final binding = WorkbenchBinding.parse(target);
      final live = await _api.snapshot();
      _connected(original);
      final pane = binding?.find(profile.session, live);
      if (pane == null) throw const HostException('changed', 'Refresh to locate the opened workspace.');
      return pane;
    } finally {
      _opening.remove(item.target);
    }
  }
}
