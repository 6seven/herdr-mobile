import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../../data/models/herdr_models.dart';
import '../../../data/repositories/fleet_repository.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/words/plural.dart';
import '../../core/kit.dart';
import 'machine_actions.dart';

class CloseWorkspaceAction extends StatelessWidget {
  const CloseWorkspaceAction({super.key, required this.machineId, this.workspaceId, this.paneId, this.onClosed})
    : assert((workspaceId == null) != (paneId == null));

  final String machineId;
  final String? workspaceId;
  final String? paneId;
  final ValueChanged<String>? onClosed;

  @override
  Widget build(BuildContext context) {
    final (machine, workspace, reason) = context.select((FleetRepository fleet) {
      final machine = fleet.connection(machineId);
      final id = workspaceId ?? machine?.paneById(paneId!)?.workspaceId;
      final workspace = id == null ? null : machine?.snapshot.workspace(id);
      return (machine, workspace, _unavailable(machine, workspace, paneId));
    });
    Future<void> open() async {
      if (machine == null || workspace == null || reason != null) return;
      final navigator = Navigator.of(context)..pop();
      final closed = await showAppSheet<bool>(
        navigator.context,
        builder: (_) => _CloseWorkspaceSheet(machine: machine, workspace: workspace, paneId: paneId),
      );
      if (closed == true) onClosed?.call(workspace.id);
    }

    final action = SheetAction(
      icon: LucideIcons.squareX,
      label: 'Close workspace…',
      destructive: true,
      unavailable: reason,
      onTap: open,
    );
    return SheetActionRow(action: action, onTap: open);
  }
}

String? _unavailable(MachineConnection? machine, Workspace? workspace, String? paneId) {
  if (machine == null) return 'The machine was removed.';
  if (!machine.isLive) return '${machine.profile.label} is offline. Reconnect to close this workspace.';
  if (workspace == null) return 'This workspace is already closed.';
  if (paneId != null && machine.paneById(paneId)?.workspaceId != workspace.id) {
    return 'This pane is no longer in the workspace.';
  }
  final tree = workspace.worktree;
  if (tree != null &&
      !tree.isLinked &&
      machine.snapshot.workspaces.any((w) => w.worktree?.isLinked == true && w.worktree!.repoKey == tree.repoKey)) {
    return MachineActions.openWorktreesReason;
  }
  return null;
}

/// The hold belongs to the tabs, panes and active agents the person saw. An
/// unrelated pane repaint must not reset it; a different target must.
class _Impact extends LocalKey {
  const _Impact(this.name, this.details, this.members);

  factory _Impact.of(MachineConnection machine, Workspace workspace) {
    final snapshot = machine.snapshot;
    final members = <Object>{for (final tab in snapshot.tabsOf(workspace.id)) tab.id};
    var working = 0;
    var waiting = 0;
    for (final pane in snapshot.panes.where((p) => p.workspaceId == workspace.id)) {
      final isAgent = pane.agent != null && pane.restoreError == null && !machine.keeperPanes.containsKey(pane.id);
      final active = isAgent && (pane.status == AgentStatus.working || pane.status == AgentStatus.blocked);
      members.add((pane.id, pane.tabId, active ? pane.agent : null, active ? pane.status : null));
      if (active && pane.status == AgentStatus.working) working++;
      if (active && pane.status == AgentStatus.blocked) waiting++;
    }
    final details = [
      '${machine.profile.label} · ${countOf(workspace.tabCount, 'tab')} · ${countOf(workspace.paneCount, 'pane')}',
      if (working > 0) '${countOf(working, 'agent')} ${plural(working, 'is', 'are')} working.',
      if (waiting > 0) '${countOf(waiting, 'agent')} ${plural(waiting, 'is', 'are')} waiting for input.',
      '',
      'Programs in these panes will stop. Saved files and Git worktrees stay on disk.',
      if (workspace.worktree?.isLinked == true) 'Find this folder under Closed worktrees.',
      '',
      'Hold to confirm.',
    ].join('\n');
    return _Impact(workspace.label.isEmpty ? workspace.id : workspace.label, details, members);
  }

  final String name;
  final String details;
  final Set<Object> members;

  @override
  bool operator ==(Object other) =>
      other is _Impact && name == other.name && details == other.details && setEquals(members, other.members);

  @override
  int get hashCode => Object.hash(name, details, Object.hashAllUnordered(members));
}

class _CloseWorkspaceSheet extends StatefulWidget {
  const _CloseWorkspaceSheet({required this.machine, required this.workspace, required this.paneId});
  final MachineConnection machine;
  final Workspace workspace;
  final String? paneId;

  @override
  State<_CloseWorkspaceSheet> createState() => _CloseWorkspaceSheetState();
}

class _CloseWorkspaceSheetState extends State<_CloseWorkspaceSheet> {
  bool _busy = false;
  bool _needsCheck = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) SheetScope.maybeOf(context)?.position.expand();
    });
  }

  ({_Impact? impact, String? reason, bool gone}) _scope(FleetRepository fleet) {
    final machine = fleet.connection(widget.machine.profile.id);
    if (machine == null || machine != widget.machine) {
      return (impact: null, reason: 'The machine connection changed. Reopen the menu.', gone: false);
    }
    final workspace = machine.snapshot.workspace(widget.workspace.id);
    final reason = _unavailable(machine, workspace, widget.paneId);
    return (
      impact: reason == null ? _Impact.of(machine, workspace!) : null,
      reason: reason,
      gone: machine.isLive && workspace == null,
    );
  }

  Future<void> _checkWorkspace({_Impact? consent}) async {
    final fleet = context.read<FleetRepository>();
    final shown = _scope(fleet);
    if (_busy || shown.reason != null || (consent != null && shown.impact != consent)) return;
    final machine = widget.machine;
    final id = widget.workspace.id;
    final route = ModalRoute.of(context)!;
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await machine.refresh().timeout(Dwell.refreshTimeout);
    } on Exception {
      if (mounted) {
        setState(() {
          _busy = false;
          _needsCheck = true;
          _error = 'Couldn’t check the workspace. Reconnect and try again.';
        });
      }
      return;
    }
    if (!mounted || !route.isCurrent) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    final current = _scope(fleet);
    if (current.gone) {
      navigator.pop(true);
      return;
    }
    if (consent == null || current.impact != consent) {
      setState(() {
        _busy = false;
        _needsCheck = false;
        _error = consent == null ? null : 'The workspace changed. Review it and hold again.';
      });
      return;
    }
    final hasWorktree = machine.snapshot.workspace(id)?.worktree != null;
    final (:error, :needsCheck) = await MachineActions(machine).closeWorkspace(id);
    final sameMachine = fleet.connection(machine.profile.id) == machine;
    if (error == null && hasWorktree && sameMachine && machine.isLive) {
      unawaited(machine.loadBranches(every: true));
    }
    if (!mounted || !route.isActive) return;
    if (error != null || !sameMachine) {
      setState(() {
        _busy = false;
        _error = error;
        _needsCheck = needsCheck;
      });
    } else if (route.isCurrent) {
      navigator.pop(true);
    } else {
      navigator.removeRoute(route, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (:impact, :reason, :gone) = context.select(_scope);
    final label = widget.workspace.label;
    return SheetScaffold(
      title: 'Close ${impact?.name ?? (label.isEmpty ? widget.workspace.id : label)}?',
      kind: SheetKind.message,
      actions: [
        if (gone && !_busy)
          AppButton(label: 'Done', expand: true, onPressed: () => Navigator.of(context).pop(true))
        else if (_needsCheck && impact != null && !_busy)
          AppButton(label: 'Check status', expand: true, onPressed: () => _checkWorkspace())
        else if (impact != null && !_busy)
          HoldConfirmButton(
            key: impact,
            label: 'Close workspace',
            onConfirmed: () => _checkWorkspace(consent: impact),
          )
        else
          AppButton(
            label: 'Close workspace',
            kind: AppButtonKind.danger,
            expand: true,
            loading: _busy,
            onPressed: null,
          ),
        if (!gone || _busy)
          AppButton(
            label: _busy ? 'Dismiss' : 'Cancel',
            kind: AppButtonKind.secondary,
            expand: true,
            onPressed: () => Navigator.of(context).pop(false),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(reason ?? impact!.details, style: Type.compact.copyWith(color: context.ds.textSecondary)),
          if (_error != null && reason == null)
            Padding(
              padding: const EdgeInsets.only(top: Gap.sm),
              child: Text(_error!, style: Type.compact.copyWith(color: context.ds.dangerText)),
            ),
        ],
      ),
    );
  }
}
