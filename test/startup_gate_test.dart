import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/startup/startup_gate.dart';

void main() {
  testWidgets('first frame is painted at once and the app is built after the steps', (t) async {
    final done = Completer<void>();
    await t.pumpWidget(StartupGate(
      steps: [StartupStep('cfg', () => done.future)],
      builder: () => const MaterialApp(home: Text('APP', key: ValueKey('app'))),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const ValueKey('app')), findsNothing);
    done.complete();
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('app')), findsOneWidget);
  });

  testWidgets('a step that takes too long shows Retry, and Retry builds the app', (t) async {
    var calls = 0;
    await t.pumpWidget(StartupGate(
      steps: [
        StartupStep('cfg', () {
          calls++;
          return calls == 1 ? Completer<void>().future : Future.value();
        }, timeout: const Duration(seconds: 2)),
      ],
      builder: () => const MaterialApp(home: Text('APP', key: ValueKey('app'))),
    ));
    await t.pump(const Duration(seconds: 3));
    expect(find.byKey(const ValueKey('startup-failed')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('startup-retry')));
    await t.pump();
    await t.pump();
    expect(calls, 2);
    expect(find.byKey(const ValueKey('app')), findsOneWidget);
  });

  testWidgets('a failing step never builds the app', (t) async {
    await t.pumpWidget(StartupGate(
      steps: [StartupStep('cfg', () => Future.error(StateError('x')))],
      builder: () => const MaterialApp(home: Text('APP', key: ValueKey('app'))),
    ));
    await t.pump();
    await t.pump();
    expect(find.byKey(const ValueKey('app')), findsNothing);
    expect(find.byKey(const ValueKey('startup-retry')), findsOneWidget);
  });
}
