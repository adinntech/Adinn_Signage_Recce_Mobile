import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/common_widgets.dart' show AdinnLogo;

/// Start-up timeline (elapsed ms since the process reached Dart). Printed in every build mode with a fixed tag, so a slow start
/// on a phone can be read from `adb logcat -s flutter`. Stage names only: never tokens, ids, coordinates or server addresses.
class StartupLog {
  StartupLog._();
  static final Stopwatch _sw = Stopwatch()..start();
  static final stages = <String, int>{};
  static void mark(String stage) {
    final ms = _sw.elapsedMilliseconds;
    stages[stage] = ms;
    // ignore: avoid_print
    print('[startup] $stage $ms ms');
  }
}

/// Paints a Flutter frame AT ONCE (so the Android launch splash goes away) and then runs the few steps that must finish before the
/// app may be built. Each step has its own time limit; when one fails or takes too long a recovery screen with Retry is shown
/// instead of a frozen splash. Nothing is skipped: the app is never built without its required configuration.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.steps, required this.builder});

  /// Required steps in order, each with a name (for the log) and a time limit.
  final List<StartupStep> steps;
  final Widget Function() builder;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class StartupStep {
  const StartupStep(this.name, this.run, {this.timeout = const Duration(seconds: 8)});
  final String name;
  final Future<void> Function() run;
  final Duration timeout;
}

class _StartupGateState extends State<StartupGate> {
  Widget? _app;
  String? _failed;
  var _running = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => StartupLog.mark('first-frame'));
    _start();
  }

  Future<void> _start() async {
    if (_running) return; // one attempt at a time (repeated Retry taps)
    _running = true;
    setState(() => _failed = null);
    for (final s in widget.steps) {
      try {
        await s.run().timeout(s.timeout);
        StartupLog.mark(s.name);
      } catch (e) {
        StartupLog.mark('${s.name}-failed:${e is TimeoutException ? 'timeout' : 'error'}');
        _running = false;
        if (mounted) setState(() => _failed = s.name);
        return;
      }
    }
    _running = false;
    if (!mounted) return;
    setState(() => _app = widget.builder());
    StartupLog.mark('app-built');
  }

  @override
  Widget build(BuildContext context) {
    final app = _app;
    if (app != null) return app;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: AdinnColors.red),
      home: Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const AdinnLogo(size: 64, light: true),
            const SizedBox(height: 28),
            if (_failed == null)
              const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white70))
            else ...[
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 32),
                child: Text('The app could not finish starting. Please try again.', key: ValueKey('startup-failed'), textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 15)),
              ),
              const SizedBox(height: 16),
              FilledButton(key: const ValueKey('startup-retry'), style: FilledButton.styleFrom(backgroundColor: AdinnColors.red), onPressed: _start, child: const Text('Retry')),
            ],
          ]),
        ),
      ),
    );
  }
}
