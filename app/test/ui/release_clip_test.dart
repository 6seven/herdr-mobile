// RELEASE_CLIP=1 flutter test test/ui/release_clip_test.dart
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:herdr_mobile/data/models/machine_profile.dart';
import 'package:herdr_mobile/ui/features/pane/pane_screen.dart';
import 'package:herdr_mobile/ui/shell/home_shell.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/clip_recorder.dart';
import '../support/shot.dart';
import '../support/workbench_host.dart';
import 'board_support.dart';
import 'ui_harness.dart' show settle;

void main() {
  if (Platform.environment['RELEASE_CLIP'] != '1') {
    test('release walkthrough', () {}, skip: 'set RELEASE_CLIP=1 to record frames');
    return;
  }
  final dir = Platform.environment['RELEASE_CLIP_DIR'] ?? '/tmp/release_clip';
  setUpAll(loadAppFonts);

  testWidgets('0.1.74 opens a project workspace and checks usage on the same machine', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final host = WorkbenchHost();
    final board = await BoardHarness.create([
      (
        profile: MachineProfile(id: 'mac', label: 'Mac mini', username: 'test', host: 'mac.test', session: 'pmgr'),
        snapshot: host.snapshot,
      ),
    ]);
    final transport = board.transports['mac']!;
    transport.onHostCall = host.answer;
    transport.paneText = '\$ git branch --show-current\nmain\n\n\$ ';
    final rec = ClipRecorder(dir);
    try {
      await shoot(
        tester,
        const HomeShell(),
        '$dir/last.png',
        wrap: (app) => MultiProvider(providers: board.providers, child: rec.wrap(app)),
        pump: (t) async {
          await settle(t);
          rec.chapter(1, 2, 'Open a project workspace');
          await rec.hold(t, const Duration(milliseconds: 600));
          await rec.tap(t, find.text('Workbench'), 'Open Workbench');
          await rec.hold(t, const Duration(milliseconds: 950));
          await rec.tap(t, find.text('Projects'), 'Choose Projects');
          await rec.hold(t, const Duration(milliseconds: 1300));
          await rec.tap(t, find.text('Canopy').first, 'Open the project terminal');
          await rec.hold(t, const Duration(milliseconds: 1200));
          expect(find.byType(PaneScreen), findsOneWidget);
          expect(host.writes, isEmpty);
          await rec.tap(t, find.byTooltip('Back').last, 'Back to projects');
          await rec.hold(t, const Duration(milliseconds: 500));
          await rec.tap(t, find.byTooltip('Back').last, 'Back to Workbench');
          await rec.hold(t, const Duration(milliseconds: 500));
          rec.chapter(2, 2, 'Check usage on this machine');
          await rec.tap(t, find.text('Usage'), 'Open Usage');
          await rec.hold(t, const Duration(milliseconds: 1500));
          expect(find.text('Quotas'), findsOneWidget);
          await rec.tap(t, find.text('Daily'), 'View daily token counts');
          await rec.hold(t, const Duration(milliseconds: 1400));
          expect(find.textContaining('2,050'), findsWidgets);
        },
      );
      expect(tester.takeException(), isNull);
      rec.finish();
    } finally {
      await tester.pumpWidget(const SizedBox());
      board.dispose();
    }
  });
}
