import 'dart:async';

import 'package:herdr_mobile/ui/core/kit.dart' show Dwell;

import '../../../data/models/herdr_models.dart';
import '../../../data/repositories/machine_connection.dart';
import '../../../data/services/herdr_api.dart';
import '../../../data/services/herdr_transport.dart';

typedef WorkspaceCloseResult = ({String? error, bool needsCheck});

/// Runs a management action on one machine, then refreshes its lists.
class MachineActions {
  MachineActions(this.machine);

  final MachineConnection machine;

  static const openWorktreesReason = 'Worktrees are open · close them first';

  Future<String?> renameWorkspace(String workspaceId, String label) =>
      _run(() => machine.api.renameWorkspace(workspaceId, label));

  Future<String?> renamePane(String paneId, String label) => _run(() => machine.api.renamePane(paneId, label));

  static final _closing = Expando<Map<String, Future<WorkspaceCloseResult>>>();

  Future<WorkspaceCloseResult> closeWorkspace(String workspaceId) {
    final pending = _closing[machine] ??= {};
    return pending.putIfAbsent(
      workspaceId,
      () => _perform(() => machine.api.closeWorkspace(workspaceId), goneIsFine: true, closedWorkspace: workspaceId)
          .whenComplete(() {
            pending.remove(workspaceId);
          }),
    );
  }

  Future<String?> closePane(String paneId) => _run(() => machine.api.closePane(paneId), goneIsFine: true);

  /// Removes the linked worktree at [path]: its folder goes, its branch stays.
  /// [workspaceId] is the workspace herdr has open for it. When herdr has it
  /// closed ([workspaceId] null) it is opened first, from [repoPath] (the
  /// repo's main checkout, required then: [HerdrApi.openWorktree]), because
  /// herdr removes a checkout by workspace. Opening it also opens the main
  /// checkout's workspace if that was closed, and a refused removal leaves
  /// the opened one: both are closed again, so nothing the person did not
  /// open is left on Machines. Never forced: a checkout with uncommitted
  /// changes is refused by git and nothing is deleted. herdr's own refusal
  /// (`dirty_worktree_requires_force`, measured on 0.9.3 and 0.9.5) tells the
  /// reader to pass `--force`, which this app has no way to do, so it is said
  /// otherwise.
  Future<String?> removeWorktree({required String path, String? workspaceId, String? repoPath}) async {
    assert(workspaceId != null || repoPath != null, 'a closed checkout is opened from its repo');
    final mainWasOpen = repoPath == null || machine.places.isOpenCheckout(repoPath);
    // The workspace this call opened for the checkout.
    String? openedHere;
    final error = await _run(() async {
      var id = workspaceId;
      if (id == null) {
        final opened = await machine.api.openWorktree(repoPath: repoPath!, path: path);
        id = opened.workspaceId;
        if (!opened.alreadyOpen) openedHere = id;
      }
      try {
        await machine.api.removeWorktree(id);
      } on HerdrApiException catch (e) {
        if (e.code == 'dirty_worktree_requires_force') {
          throw HerdrApiException(e.code, 'It has uncommitted changes. Nothing was removed.');
        }
        rethrow;
      }
    });
    final stray = [
      if (error != null) ?openedHere,
      if (workspaceId == null && !mainWasOpen) ?machine.places.workspaceAt(repoPath),
    ];
    if (stray.isNotEmpty) {
      for (final id in stray) {
        try {
          await machine.api.closeWorkspace(id);
        } on Exception {
          // The person can close it.
        }
      }
      try {
        await machine.refresh().timeout(Dwell.refreshTimeout);
      } on Exception {
        // Offline or slow: events bring the lists up to date when it returns.
      }
    }
    // What the closed list shows is what is really there.
    if (machine.isLive) unawaited(machine.loadBranches(every: true));
    if (error == null) return null;
    return error.trim().isEmpty ? 'It may have uncommitted changes. Nothing was removed.' : error;
  }

  /// Adds a tab to [workspace], in the folder its first pane is in.
  Future<({String? error, String? paneId})> newTab(Workspace workspace) async {
    String? paneId;
    final error = await _run(() async {
      paneId = (await machine.api.createTab(workspaceId: workspace.id, cwd: _folderOf(workspace))).rootPaneId;
    });
    return (error: error, paneId: error == null ? paneId : null);
  }

  /// Where the workspace is working: the cwd of its first pane that has one.
  String? _folderOf(Workspace workspace) {
    final snap = machine.snapshot;
    for (final tab in snap.tabsOf(workspace.id)) {
      for (final pane in snap.panesOf(tab.id)) {
        final cwd = pane.cwd;
        if (cwd != null && cwd.startsWith('/')) return cwd;
      }
    }
    return null;
  }

  Future<String?> _run(Future<void> Function() call, {bool goneIsFine = false}) async =>
      (await _perform(call, goneIsFine: goneIsFine)).error;

  Future<WorkspaceCloseResult> _perform(
    Future<void> Function() call, {
    bool goneIsFine = false,
    String? closedWorkspace,
  }) async {
    String? problem;
    var uncertain = false;
    try {
      await call();
    } on HerdrUnsupportedException {
      final v = machine.snapshot.version;
      problem =
          'herdr${v.isEmpty ? '' : ' $v'} on ${machine.profile.label} can’t do this. '
          'Update herdr on that machine.';
    } on HerdrApiException catch (e) {
      if (closedWorkspace != null && e.code == 'workspace_group_close_required') {
        problem = openWorktreesReason;
      } else if (e.isNotFound) {
        problem = goneIsFine ? null : 'It was already closed on the machine.';
      } else {
        problem = e.message;
        uncertain = e.code == 'timeout';
      }
    } on HerdrTransportException catch (e) {
      problem = e.message;
      uncertain = !e.fatal;
    } on TimeoutException {
      problem = 'The machine didn’t answer in time.';
      uncertain = true;
    }
    var fresh = false;
    try {
      if (closedWorkspace == null || machine.isLive) {
        await machine.refresh().timeout(Dwell.refreshTimeout);
        fresh = machine.isLive;
      }
    } on Exception {
      // Offline or slow: events bring the lists up to date when it returns.
    }
    if (uncertain && closedWorkspace != null) {
      if (!fresh) {
        return (
          error: 'Couldn’t verify whether the workspace closed. Check its status before trying again.',
          needsCheck: true,
        );
      }
      problem = machine.snapshot.workspace(closedWorkspace) == null
          ? null
          : 'The machine still shows the workspace open. Review it before trying again.';
    }
    return (error: problem, needsCheck: false);
  }
}
