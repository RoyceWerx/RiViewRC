import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:opview/app.dart';
import 'package:opview/selfdrive/ui/demo_mode.dart';

Future<void> _loadRoboto() async {
  final loader = FontLoader('Roboto');
  final data = File('assets/fonts/Roboto.ttf').readAsBytesSync();
  loader.addFont(Future.value(ByteData.sublistView(data)));
  await loader.load();
}

void main() {
  setUpAll(_loadRoboto);

  testWidgets('connect screen offers interactive demo', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(const OpviewApp());
    await tester.pump();
    expect(find.text('Try Interactive Demo'), findsOneWidget);

    await tester.tap(find.byKey(const Key('try-interactive-demo')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DemoModeScreen), findsOneWidget);
    expect(find.text('Highway Cruise'), findsOneWidget);
  });

  testWidgets('demo scenarios drive the real HUD cues', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(const MaterialApp(home: DemoModeScreen()));
    await tester.pump();

    expect(find.text('Springbock · USB 3 · 21 ms'), findsOneWidget);
    expect(find.text('70'), findsWidgets);

    await tester.tap(find.byKey(const Key('scenario-turnSlowdown')));
    await tester.pump();
    expect(find.text('Slowing for turn · 15 mph'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scenario-blinkerConfirm')));
    await tester.pump();
    // Imperial formatter renders 85 m as feet.
    expect(find.textContaining('Signal → to take turn'), findsOneWidget);
    await tester.tap(find.byKey(const Key('flick-blinker')));
    await tester.pump();
    expect(find.textContaining('Signal → to take turn'), findsNothing);
    expect(find.text('Slowing for turn · 15 mph'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scenario-autoCountdown')));
    await tester.pump();
    expect(find.textContaining('Turn right in'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scenario-highwayExit')));
    await tester.pump();
    expect(find.text('Slowing for exit · 40 mph'), findsOneWidget);

    await tester.tap(find.byKey(const Key('scenario-roundabout')));
    await tester.pump();
    expect(find.text('Slowing for roundabout · 13 mph'), findsOneWidget);

    await tester.tap(find.byKey(const Key('jetlink-toggle')));
    await tester.pump();
    expect(find.text('Chronos fallback'), findsOneWidget);

    await tester.tap(find.byKey(const Key('jetlink-toggle')));
    await tester.pump();
    expect(find.text('Springbock · USB 3 · 21 ms'), findsOneWidget);

    await tester.tap(find.byKey(const Key('demo-bar-toggle')));
    await tester.pump();
    expect(find.text('Show demo scenarios'), findsOneWidget);
  });
}
