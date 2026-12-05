import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/host/host_link.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/workbench_repository.dart';
import 'package:herdr_mobile/data/services/herdr_api.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/workbench/workbench_usage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/workbench_host.dart';
import 'ui/board_support.dart';
import 'ui/ui_harness.dart' show settle;

void main() {
  const profile = MachineProfile(id: 'one', label: 'Machine', host: 'fixture', username: 'owner', session: 'pmgr');
  late WorkbenchHost host;
  late WorkbenchRepository repo;
  var generation = 1;
  const issue = WorkbenchItem('issue', '43', 'Prepare lighting', '', redmine: 'studio');
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    host = WorkbenchHost();
    generation = 1;
    repo = WorkbenchRepository(profile, HerdrApi(host), () => true, () => generation);
  });
  testWidgets('opening and leaving a workbench list holds the machine only while the list is open', (tester) async {
    final board = await BoardHarness.create([(profile: profile, snapshot: host.snapshot)]);
    board.transports[profile.id]!.onHostCall = host.answer;
    try {
      await pumpBoard(tester, board);
      await tester.tap(find.text('Workbench'));
      await settle(tester);
      await tester.tap(find.text('Projects'));
      await settle(tester);
      expect(board.fleet.heldPages, ['Workbench']);
      await tester.tap(find.byTooltip('Back'));
      await settle(tester);
      expect(board.fleet.heldPages, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await teardownBoard(tester, board);
    }
  });
  test('identical titles and issue numbers retain their workspace and instance identities', () async {
    final issues = await repo.list(WorkbenchList.issues);
    expect(issues.map((i) => i.target), ['issue:studio:42', 'issue:partner:42', 'issue:studio:43']);
    final caps = await repo.capabilities();
    final live = await HerdrApi(host).snapshot();
    final b = caps.bindings['project:game']!;
    expect(b.find('pmgr', live)?.id, 'p1');
    expect(b.find('other', live), isNull);
    host.snapshot['panes'][0]['terminal_id'] = 'replaced';
    expect(b.find('pmgr', await HerdrApi(host).snapshot()), isNull);
    final other = WorkbenchRepository(profile.copyWith(username: 'another'), HerdrApi(host), () => false, () => 2);
    expect(await other.cached(WorkbenchList.issues), isNull);
    expect((await repo.cached(WorkbenchList.issues))?.length, 3);
  });
  test('existing pane opens read-only and a duplicate tap cannot create or bind twice', () async {
    final existing = await repo.open(const WorkbenchItem('project', 'game', 'Canopy', ''), allowCreate: false);
    expect(existing.id, 'p1');
    expect(host.writes, isEmpty);
    final first = repo.open(issue, allowCreate: true, bindProject: 'game');
    await expectLater(repo.open(issue, allowCreate: true, bindProject: 'game'), throwsA(isA<HostException>()));
    expect((await first).id, 'p1');
    expect(host.writes, ['bind:studio:43:game', 'open:issue:43']);
    expect((await repo.open(issue, allowCreate: true)).id, 'p1');
    expect(host.writes.length, 2);
  });
  test('losing the connection between lookup and creation prevents writes', () async {
    final entered = Completer<void>(), hold = Completer<void>();
    host.onHostCall = (svc, method, args) async {
      if (method == 'capabilities') {
        entered.complete();
        await hold.future;
      }
      return host.answer(svc, method, args);
    };
    final open = repo.open(issue, allowCreate: true);
    await entered.future;
    generation++;
    hold.complete();
    await expectLater(open, throwsA(isA<HostException>()));
    expect(host.writes, isEmpty);
  });
  test('binding an unbound issue with an existing pane reuses the original terminal', () async {
    host.created = true;
    expect((await repo.open(issue, allowCreate: false, bindProject: 'game')).id, 'p1');
    expect(host.writes, ['bind:studio:43:game']);
  });
  test('offline lists survive restart and can be opened after reconnecting', () async {
    final online = await repo.list(WorkbenchList.projects);
    var live = false;
    final reopened = WorkbenchRepository(profile, HerdrApi(host), () => live, () => generation);
    final saved = (await reopened.cached(WorkbenchList.projects))!;
    expect(saved.first.target, online.first.target);
    await expectLater(reopened.open(saved.first, allowCreate: true), throwsA(isA<HostException>()));
    expect(host.writes, isEmpty);
    live = true;
    generation++;
    expect((await reopened.open(saved.first, allowCreate: false)).id, 'p1');
    expect(host.writes, isEmpty);
  });
  test('an outdated helper still allows a directly verified live pane', () async {
    host.supported = false;
    await expectLater(repo.capabilities(), throwsA(isA<HostException>()));
    final pane = (await HerdrApi(host).snapshot()).panes.last;
    expect((await repo.livePane(pane)).id, 'p3');
  });
  test('usage distinguishes zero and unknown and preserves partial providers', () async {
    final usage = await repo.usage(cachedOnly: true);
    usage['quota_error'] = 'Quota offline';
    final limits = usageRows(usage, UsageTab.quota).whereType<EntityRow>().map((r) => r.subtitle);
    expect(limits, contains(startsWith('0% remaining')));
    expect(limits, contains(startsWith('Unknown remaining')));
    expect(limits, contains(startsWith('81.5% remaining')));
    expect(
      usageRows(usage, UsageTab.daily).whereType<EntityRow>().last.subtitle,
      contains('Weekly quota used · Unknown'),
    );
  });
}
