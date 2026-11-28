// RELEASE_CLIP=1 flutter test test/ui/release_clip_test.dart
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/ui/core/kit.dart';
import 'package:herdr_mobile/ui/features/machines/machine_screen.dart';
import 'package:herdr_mobile/ui/features/pane/pane_screen.dart';
import 'package:provider/provider.dart';

import '../support/clip_recorder.dart';
import '../support/shot.dart';
import 'board_support.dart';
import 'ui_harness.dart' show settle, snapshotWith;

void main() {
  if (Platform.environment['RELEASE_CLIP'] != '1') {
    test('release walkthrough', () {}, skip: 'set RELEASE_CLIP=1 to record frames');
    return;
  }
  final dir = Platform.environment['RELEASE_CLIP_DIR'] ?? '/tmp/release_clip';
  setUpAll(loadAppFonts);

  testWidgets('0.1.73 closes the workspace from its terminal', (tester) async {
    const docsPane = (id: 'w2:p1', ws: 'w2', agent: null, status: 'idle');
    const docsWorkspace = (id: 'w2', label: 'docs');
    const titles = {'w1:p1': 'Release checks', 'w1:p2': 'Tests', 'w1:p3': 'Shell', 'w2:p1': 'Documentation'};
    final snapshot = snapshotWith(
      const [
        (id: 'w1:p1', ws: 'w1', agent: null, status: 'idle'),
        (id: 'w1:p2', ws: 'w1', agent: 'codex', status: 'working'),
        (id: 'w1:p3', ws: 'w1', agent: null, status: 'idle'),
        docsPane,
      ],
      workspaces: const [(id: 'w1', label: 'herdr-mobile'), docsWorkspace],
      title: (id) => titles[id]!,
      cwd: (id) => id == docsPane.id ? '/projects/docs' : '/projects/herdr-mobile',
    );
    snapshot['version'] = '0.9.5';
    final h = await BoardHarness.create([
      (profile: MachineProfile(id: 'mac', label: 'Mac mini', host: 'mac.test', username: 'test'), snapshot: snapshot),
    ]);
    final transport = h.transports['mac']!;
    transport.paneText = '\$ git branch --show-current\nrelease/mobile\n\n\$ ';
    transport.answers['workspace.close'] = {'type': 'workspace_closed'};
    final rec = ClipRecorder(dir);
    try {
      await shoot(
        tester,
        MachineScreen(machine: h.fleet.connection('mac')!),
        '$dir/last.png',
        wrap: (app) => MultiProvider(providers: h.providers, child: rec.wrap(app)),
        pump: (t) async {
          await settle(t);
          await t.tap(find.text('Release checks'));
          await settle(t);
          rec.chapter(1, 1, 'Close a workspace from its terminal', top: true);
          await rec.hold(t, const Duration(milliseconds: 900));
          await rec.tap(t, find.byTooltip('Pane options'), 'Open pane options');
          await rec.hold(t, const Duration(milliseconds: 950));
          await rec.tap(t, find.text('Close workspace…'), 'Choose Close workspace');
          await rec.hold(t, const Duration(milliseconds: 2100));
          expect(find.text('Close herdr-mobile?'), findsOneWidget);
          expect(transport.calls.where((call) => call.$1 == 'workspace.close'), isEmpty);

          await rec.longPress(t, find.byType(HoldConfirmButton), 'Hold to close', hold: const Duration(seconds: 1));
          expect(transport.calls.where((call) => call.$1 == 'workspace.close').single.$2, {'workspace_id': 'w1'});
          transport.snapshot = snapshotWith(
            const [docsPane],
            workspaces: const [docsWorkspace],
            title: (id) => titles[id]!,
            cwd: (_) => '/projects/docs',
          )..['version'] = snapshot['version'];
          await h.fleet.connection('mac')!.refresh();
          await rec.hold(t, const Duration(milliseconds: 1350));
          expect(find.byType(PaneScreen), findsNothing);
          expect(find.text('Documentation'), findsOneWidget);
          expect(find.text('Release checks'), findsNothing);
        },
      );
      expect(tester.takeException(), isNull);
      rec.finish();
    } finally {
      await tester.pumpWidget(const SizedBox());
      h.dispose();
    }
  });
}
