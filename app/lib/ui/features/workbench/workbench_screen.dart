import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../data/host/host_link.dart';
import '../../../data/models/herdr_models.dart' show Pane;
import '../../../data/repositories/agent_screens.dart';
import '../../../data/repositories/fleet_repository.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/repositories/workbench_repository.dart';
import '../../core/kit.dart';
import '../agents/agent_navigation.dart';
import 'workbench_usage.dart';

enum _Page {
  issues('Issues', LucideIcons.listChecks, WorkbenchList.issues),
  projects('Projects', LucideIcons.folder, WorkbenchList.projects),
  workspaces('Workspaces', LucideIcons.panelsTopLeft, WorkbenchList.workspaces),
  usage('Usage', LucideIcons.chartColumn, null);

  const _Page(this.label, this.icon, this.list);
  final String label;
  final IconData icon;
  final WorkbenchList? list;
}

class WorkbenchScreen extends StatefulWidget {
  const WorkbenchScreen({super.key});
  @override
  State<WorkbenchScreen> createState() => _WorkbenchScreenState();
}

class _WorkbenchScreenState extends State<WorkbenchScreen> {
  static const _last = 'workbench.last_machine';
  String? selected;
  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted && selected == null) setState(() => selected = prefs.getString(_last));
    });
  }

  @override
  Widget build(BuildContext context) {
    final machines = context.watch<FleetRepository>().connections;
    final machine = machines.where((m) => m.profile.id == selected).firstOrNull ?? machines.firstOrNull;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            AppTopBar(
              title: 'Workbench',
              subtitle: machine?.profile.label,
              actions: [
                if (machines.length > 1)
                  CircleButton(
                    icon: LucideIcons.server,
                    tooltip: 'Switch machine',
                    onPressed: () => showActionSheet(
                      context,
                      title: 'Switch machine',
                      actions: [
                        for (final m in machines)
                          SheetAction(
                            label: m.profile.label,
                            icon: LucideIcons.server,
                            onTap: () async {
                              setState(() => selected = m.profile.id);
                              await (await SharedPreferences.getInstance()).setString(_last, m.profile.id);
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            Expanded(
              child: CustomScrollView(
                slivers: [
                  RowList(
                    rows: [
                      if (machine == null)
                        const NoteRow(id: 'empty', text: 'Add a machine on the Machines page to use Workbench.')
                      else
                        for (final page in _Page.values)
                          ActionRow(
                            id: page.name,
                            icon: page.icon,
                            title: page.label,
                            chevron: true,
                            onTap: () {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) => _WorkspaceListPage(machine: machine, page: page),
                                ),
                              );
                            },
                          ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceListPage extends StatefulWidget {
  const _WorkspaceListPage({required this.machine, required this.page});
  final MachineConnection machine;
  final _Page page;
  @override
  State<_WorkspaceListPage> createState() => _WorkspaceListState();
}

class _WorkspaceListState extends State<_WorkspaceListPage> {
  MachineConnection get machine => widget.machine;
  WorkbenchRepository get repo => machine.workbench;
  List<WorkbenchItem>? items;
  WorkbenchCapabilities? caps;
  WorkbenchData? usage;
  String? error;
  String search = '';
  int serial = 0, epoch = 0;
  bool loading = true, acting = false, fromCache = false;
  VoidCallback? release;
  Timer? usageTimer;
  AppLifecycleListener? lifecycle;
  bool foreground = true;
  UsageTab usageTab = UsageTab.quota;

  @override
  void initState() {
    super.initState();
    epoch = machine.workbenchGeneration;
    machine.addListener(_machineChanged);
    if (widget.page == _Page.usage) {
      lifecycle = AppLifecycleListener(
        onResume: () {
          foreground = true;
          unawaited(load());
        },
        onHide: () {
          foreground = false;
          usageTimer?.cancel();
          serial++;
          setState(() => usage = null);
        },
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      release = context.read<FleetRepository>().holdAlive(machine.profile.id, page: 'Workbench');
      unawaited(load());
    });
  }

  @override
  void dispose() {
    serial++;
    lifecycle?.dispose();
    usageTimer?.cancel();
    machine.removeListener(_machineChanged);
    final releaseHold = release;
    if (releaseHold != null) scheduleMicrotask(releaseHold);
    super.dispose();
  }

  void _machineChanged() {
    if (epoch != machine.workbenchGeneration) {
      epoch = machine.workbenchGeneration;
      setState(() {
        caps = null;
        usage = null;
        error = null;
      });
      unawaited(load());
    } else if (widget.page == _Page.workspaces || widget.page == _Page.projects) {
      setState(() {});
    }
  }

  bool current(int ticket) => mounted && serial == ticket;
  Future<void> load({bool force = false}) async {
    final ticket = ++serial;
    final list = widget.page.list;
    setState(() {
      loading = true;
      error = null;
      if (list == null) usage = null;
    });
    try {
      if (list == null) {
        usageTimer?.cancel();
        if (!machine.isLive || !foreground) return;
        if (!force) {
          try {
            final cached = await repo.usage(cachedOnly: true);
            if (current(ticket)) setState(() => usage = cached);
          } on HostException catch (e) {
            if (e.code != 'USAGE_NO_CACHE') rethrow;
          }
        }
        final fresh = await repo.usage(force: force);
        if (current(ticket)) setState(() => usage = fresh);
      } else {
        final saved = await repo.cached(list);
        if (!current(ticket)) return;
        if (saved != null) {
          setState(() {
            items = saved;
            fromCache = true;
          });
        }
        if (!machine.isLive) return;
        final supported = await repo.capabilities();
        if (!current(ticket)) return;
        setState(() => caps = supported);
        final fresh = await repo.list(list);
        if (current(ticket)) {
          setState(() {
            items = fresh;
            fromCache = false;
          });
        }
      }
    } catch (e) {
      if (current(ticket)) {
        setState(() {
          error = _errorText(e);
          if (list == null) {
            usage = null;
          } else {
            caps = null;
          }
        });
      }
    } finally {
      if (current(ticket)) {
        setState(() => loading = false);
        if (list == null && machine.isLive && foreground) {
          const ttl = WorkbenchRepository.usageRefreshInterval;
          final now = DateTime.now();
          final sampled = DateTime.tryParse('${usage?['fetched_at']}');
          final remaining = sampled?.add(ttl).difference(now);
          final untilMidnight = DateTime(now.year, now.month, now.day + 1).difference(now);
          final delay = remaining != null && remaining > Duration.zero && remaining < ttl ? remaining : ttl;
          usageTimer = Timer(delay < untilMidnight ? delay : untilMidnight, () => unawaited(load()));
        }
      }
    }
  }

  bool get attached =>
      mounted && context.read<FleetRepository>().connection(machine.profile.id) == machine && machine.isLive;
  Future<void> action(Future<void> Function() fn) async {
    if (acting || !attached) return;
    setState(() {
      acting = true;
      error = null;
    });
    try {
      await fn();
    } catch (e) {
      if (mounted) {
        await load();
        if (mounted) setState(() => error = _errorText(e));
      }
    } finally {
      if (mounted) setState(() => acting = false);
    }
  }

  Future<void> terminal(Pane pane) async {
    if (!attached) return;
    await openAgent(context, PaneAgent(machine.profile.id, pane.id), view: AgentView.terminal);
  }

  Future<void> openItem(WorkbenchItem item, bool wasOpen) async {
    if (item.kind == 'issue') {
      final original = machine.workbenchGeneration;
      final detail = await repo.detail(item);
      if (!mounted || !attached) return;
      final selection = await Navigator.of(context).push<_IssueSelection>(
        MaterialPageRoute(
          builder: (_) => _IssuePage(machine: machine, item: item, detail: detail, wasOpen: wasOpen),
        ),
      );
      if (selection == null || !attached) return;
      if (original != machine.workbenchGeneration) {
        throw const HostException('link_lost', 'Connection changed. Reopen the issue to check its current binding.');
      }
      await terminal(await repo.open(item, allowCreate: !wasOpen, bindProject: selection.project));
    } else {
      await terminal(await repo.open(item, allowCreate: !wasOpen));
    }
  }

  Future<void> openLive(String workspace) async {
    final candidates = machine.snapshot.panes
        .where((p) => p.workspaceId == workspace && p.restoreError == null)
        .toList();
    if (candidates.isEmpty) throw const HostException('changed', 'No available pane. Refresh the workspace list.');
    Pane? choice;
    if (candidates.length == 1) {
      choice = candidates.first;
    } else {
      final tabs = {
        for (final tab in machine.snapshot.tabsOf(workspace)) tab.id: tab.label.isEmpty ? tab.id : tab.label,
      };
      choice = await Navigator.of(context).push<Pane>(
        MaterialPageRoute(
          builder: (ctx) => _RowsPage(
            title: 'Choose a pane',
            rows: [
              for (final p in candidates)
                ActionRow(
                  id: p.id,
                  title: p.label ?? (p.title.isEmpty ? p.id : p.title),
                  subtitle: '${tabs[p.tabId] ?? p.tabId} · ${p.id}',
                  onTap: () => Navigator.pop(ctx, p),
                ),
            ],
          ),
        ),
      );
    }
    if (choice != null && attached) await terminal(await repo.livePane(choice));
  }

  List<RowSpec> inventory(bool connected) {
    final rows = <RowSpec>[];
    final seen = <String>{};
    final snapshot = machine.snapshot;
    final query = search.trim().toLowerCase();
    final sameSession = caps?.session == machine.profile.session;
    if (caps != null && !sameSession) {
      rows.add(NoteRow(id: 'session', text: 'Open pmgr targets from the Herdr session ${caps!.session}.'));
    }
    for (final item in items ?? const <WorkbenchItem>[]) {
      final saved = caps?.bindings[item.target];
      final pane = saved?.find(machine.profile.session, snapshot);
      final replaced = pane == null && saved != null && sameSession && snapshot.workspace(saved.workspace) != null;
      if (pane != null) seen.add(pane.workspaceId);
      final issue = item.kind == 'issue';
      if (!('${item.title} ${item.subtitle}').toLowerCase().contains(query)) continue;
      final status = fromCache
          ? 'Cached'
          : replaced
          ? 'Saved pane changed · check live panes'
          : pane != null
          ? 'Open workspace'
          : 'Create and open';
      rows.add(
        ActionRow(
          id: item.target,
          title: item.title,
          subtitle: [if (!issue || replaced) status, if (item.subtitle.isNotEmpty) item.subtitle].join(' · '),
          chevron: true,
          enabled: connected && !acting && !fromCache && caps != null && (issue || (sameSession && !replaced)),
          onTap: () => action(() => openItem(item, pane != null)),
        ),
      );
    }
    if (widget.page == _Page.workspaces) {
      for (final w in snapshot.workspaces) {
        if (seen.contains(w.id)) continue;
        final title = w.label.isEmpty ? w.id : w.label;
        if (!('$title ${w.id}'.toLowerCase().contains(query))) continue;
        rows.add(
          ActionRow(
            id: 'live:${w.id}',
            title: title,
            subtitle: '${connected ? 'Open' : 'Cached'} · ${w.id} · ${w.paneCount} panes',
            chevron: true,
            enabled: connected && !acting,
            onTap: () => action(() => openLive(w.id)),
          ),
        );
      }
    }
    if (rows.isEmpty && !loading && error == null && (connected || items != null)) {
      rows.add(
        NoteRow(id: 'empty', text: query.isEmpty ? 'No ${widget.page.label.toLowerCase()} to show.' : 'No matches.'),
      );
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final retained = context.select<FleetRepository, bool>((f) => f.connection(machine.profile.id) == machine);
    final connected = retained && machine.isLive;
    final isUsage = widget.page == _Page.usage;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            AppTopBar(
              title: widget.page.label,
              subtitle: machine.profile.label,
              actions: [
                CircleButton(
                  icon: LucideIcons.refreshCw,
                  tooltip: 'Refresh',
                  onPressed: connected && !loading && !acting ? () => load(force: true) : null,
                ),
              ],
            ),
            if (!isUsage)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.gutter, vertical: Gap.sm),
                child: SearchField(
                  hint: widget.page == _Page.issues
                      ? 'Search number or title'
                      : 'Search ${widget.page.label.toLowerCase()}',
                  onChanged: (s) => setState(() => search = s),
                ),
              ),
            if (isUsage)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.gutter, vertical: Gap.sm),
                child: Segmented<UsageTab>(
                  options: [for (final t in UsageTab.values) SegmentOption(t, t.label)],
                  value: usageTab,
                  onChanged: (v) => setState(() => usageTab = v),
                ),
              ),
            Expanded(
              child: AppRefresh(
                edgeOffset: 0,
                onRefresh: () async {
                  if (connected && !acting && !loading) await load(force: true);
                },
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    if (loading || acting)
                      SliverToBoxAdapter(
                        child: LoadingRow(
                          acting ? 'Opening workspace…' : 'Loading ${widget.page.label.toLowerCase()}…',
                        ),
                      ),
                    RowList(
                      rows: [
                        if (!connected)
                          NoteRow(
                            id: 'offline',
                            text: !retained
                                ? 'Machine settings changed. Return to Workbench.'
                                : isUsage
                                ? 'Reconnect to view usage for the current account.'
                                : 'Offline · showing cached entries. Reconnect to open a workspace.',
                          ),
                        if (error != null) NoteRow(id: 'error', text: error!),
                        if (connected && fromCache && !loading && !isUsage)
                          const NoteRow(id: 'cached', text: 'Showing the last saved list.'),
                        if (isUsage && connected && usage != null)
                          ...usageRows(usage!, usageTab)
                        else if (!isUsage)
                          ...inventory(connected),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _errorText(Object error) {
  if (error is HostException) {
    if (['unknown_service', 'unknown_method', 'helper_missing'].contains(error.code)) {
      return 'Update herdr-host and pmgr-redmine on this machine to use Workbench.';
    }
    return error.message;
  }
  return error.toString();
}

class _IssueSelection {
  const _IssueSelection([this.project]);
  final String? project;
}

class _IssuePage extends StatefulWidget {
  const _IssuePage({required this.machine, required this.item, required this.detail, required this.wasOpen});
  final MachineConnection machine;
  final WorkbenchItem item;
  final WorkbenchData detail;
  final bool wasOpen;
  @override
  State<_IssuePage> createState() => _IssuePageState();
}

class _IssuePageState extends State<_IssuePage> {
  WorkbenchItem? project;
  bool picking = false;
  String? error;
  Future<void> pick() async {
    if (picking) return;
    setState(() {
      picking = true;
      error = null;
    });
    try {
      final projects = await widget.machine.workbench.list(WorkbenchList.projects);
      if (!mounted) return;
      final choice = await Navigator.of(context).push<WorkbenchItem>(
        MaterialPageRoute(
          builder: (ctx) => _RowsPage(
            title: 'Choose main project',
            rows: [
              if (projects.isEmpty) const NoteRow(id: 'empty', text: 'No registered projects.'),
              for (final p in projects) ActionRow(id: p.id, title: p.title, onTap: () => Navigator.pop(ctx, p)),
            ],
          ),
        ),
      );
      if (mounted && choice != null) setState(() => project = choice);
    } catch (e) {
      if (mounted) setState(() => error = _errorText(e));
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.detail;
    final main = data['project_binding']?['main_project'];
    final bound = main is Map && main['id'] is String;
    final description = data['description'] as String?;
    return ListenableBuilder(
      listenable: widget.machine,
      builder: (context, _) => _RowsPage(
        title: '#${widget.item.id}',
        subtitle: widget.item.subtitle,
        rows: [
          HeaderRow(id: 'subject', label: data['subject'] as String? ?? widget.item.title),
          if (description != null && description.trim().isNotEmpty) NoteRow(id: 'description', text: description),
          if (error != null) NoteRow(id: 'error', text: error!),
          ActionRow(
            id: 'project',
            title: 'Main project',
            subtitle: bound ? '${main['name'] ?? main['id']}' : project?.title ?? 'Choose a project for this issue',
            chevron: !bound,
            enabled: !bound && widget.machine.isLive && !picking,
            onTap: pick,
          ),
          ActionRow(
            id: 'open',
            title: !bound
                ? 'Bind and open'
                : widget.wasOpen
                ? 'Open workspace'
                : 'Create and open',
            icon: LucideIcons.terminal,
            enabled: widget.machine.isLive && !picking && (bound || project != null),
            onTap: () => Navigator.pop(context, _IssueSelection(project?.id)),
          ),
        ],
      ),
    );
  }
}

class _RowsPage extends StatelessWidget {
  const _RowsPage({required this.title, required this.rows, this.subtitle});
  final String title;
  final String? subtitle;
  final List<RowSpec> rows;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          AppTopBar(title: title, subtitle: subtitle),
          Expanded(
            child: CustomScrollView(slivers: [RowList(rows: rows)]),
          ),
        ],
      ),
    ),
  );
}
