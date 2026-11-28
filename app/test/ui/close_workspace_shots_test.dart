// CLOSE_WORKSPACE_SHOTS=1 flutter test test/ui/close_workspace_shots_test.dart
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/data/repositories/agent_screens.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/pane/pane_screen.dart';
import 'package:provider/provider.dart';

import '../support/shot.dart';
import 'board_support.dart';
import 'ui_harness.dart' show settle, snapshotWith;

void main() {
  if (Platform.environment['CLOSE_WORKSPACE_SHOTS'] == null) {
    test('workspace close shots', () {}, skip: 'set CLOSE_WORKSPACE_SHOTS=1');
    return;
  }
  final out = Platform.environment['CLOSE_WORKSPACE_SHOTS_DIR'] ?? '/tmp/close_workspace_shots';
  setUpAll(() async {
    await loadAppFonts();
    Directory(out).createSync(recursive: true);
  });
  for (final brightness in Brightness.values) {
    for (final (size, scale) in [
      (phone, 1.0),
      (phone, 1.6),
      (const Size(320, 640), 1.0),
      (const Size(320, 640), 1.6),
      (const Size(892, 412), 1.0),
    ]) {
      final normal = size == phone && scale == 1;
      for (final state in (normal ? ['menu', 'confirm', 'offline', 'linked'] : ['confirm'])) {
        final name = '$state-${brightness.name}-${size.width.toInt()}x${size.height.toInt()}-$scale';
        testWidgets(name, (tester) async {
          final workspace = size.width == 320 && scale > 1
              ? 'mobile/release-candidate/workspace-lifecycle'
              : 'herdr-mobile';
          final snapshot = snapshotWith(
            const [
              (id: 'w1:p1', ws: 'w1', agent: null, status: 'idle'),
              (id: 'w1:p2', ws: 'w1', agent: 'codex', status: 'working'),
              (id: 'w1:p3', ws: 'w1', agent: null, status: 'idle'),
            ],
            workspaces: [(id: 'w1', label: workspace), (id: 'w2', label: 'docs')],
            title: (_) => 'Release checks',
            cwd: (_) => '/projects/herdr-mobile',
          );
          final workspaces = snapshot['workspaces'] as List;
          if (state == 'linked') {
            for (final (i, ws) in workspaces.indexed) {
              ws['worktree'] = {
                'checkout_path': i == 0 ? '/projects/herdr-mobile' : '/projects/docs',
                'repo_root': '/projects/herdr-mobile',
                'repo_name': 'herdr-mobile',
                'repo_key': '/projects/herdr-mobile/.git',
                'is_linked_worktree': i != 0,
              };
            }
          }
          final h = await BoardHarness.create([
            (
              profile: MachineProfile(id: 'mac', label: 'Mac mini', host: 'mac.test', username: 'test'),
              snapshot: snapshot,
            ),
          ]);
          h.transports['mac']!.paneText = '\$ git branch --show-current\nrelease/mobile\n\n\$ ';
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          try {
            await shoot(
              tester,
              PaneScreen(agent: PaneAgent('mac', 'w1:p1')),
              '$out/$name.png',
              brightness: brightness,
              size: size,
              wrap: (app) => MultiProvider(providers: h.providers, child: app),
              pump: (_) async {
                if (size.height < size.width) {
                  tester.view.viewInsets = const FakeViewPadding(bottom: 160 * phoneDpr);
                  await settle(tester);
                  expect(find.byTooltip('Pane options'), findsNothing);
                  tester.view.resetViewInsets();
                }
                if (state == 'offline') h.fleet.connection('mac')!.goOffline();
                await settle(tester);
                await tester.tap(find.byTooltip('Pane options'));
                await settle(tester);
                final close = find.text('Close workspace…');
                expect(close, findsOneWidget);
                if (state == 'confirm') {
                  await tester.ensureVisible(close);
                  await settle(tester);
                  await tester.tap(close);
                  await settle(tester);
                  expect(find.byType(HoldConfirmButton), findsOneWidget);
                } else if (state == 'linked') {
                  expect(find.textContaining('Worktrees are open'), findsOneWidget);
                }
              },
            );
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox());
            h.dispose();
          }
        });
      }
    }
  }
}
