import 'package:flutter/foundation.dart' show kIsWeb;
import 'dart:async';

import 'package:flutter/material.dart';

import 'core/startup/startup_gate.dart';


import 'app.dart';
import 'core/network/api_config.dart';
import 'core/widgets/common_widgets.dart' show preloadAdinnLogo;
import 'data/storage/local_store.dart';
import 'data/storage/media_storage.dart';
import 'features/live_recce/data/live_services.dart';
import 'state/app_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  StartupLog.mark('binding');
  // runApp at once: a Flutter frame replaces the Android launch splash immediately. Before, main() awaited the saved server
  // (SharedPreferences platform call) and the logo before runApp, so a slow / stuck platform call kept the black launch splash on
  // screen with nothing to retry (seen on a Samsung: first frame after 4 min on a warm start).
  unawaited(preloadAdinnLogo()); // nice to have, never awaited
  runApp(StartupGate(
    steps: [
      // Required: requests must go to the server the person chose. On failure the Retry screen shows; never the default server.
      StartupStep('server-config', ApiConfig.load, timeout: const Duration(seconds: 8)),
    ],
    builder: () {
      final controller = AppController(
        // path_provider has no web implementation: the offline demo keeps its data in memory on Chrome.
        store: kIsWeb ? MemoryLocalStore() : FileLocalStore(),
        media: MediaStorage(),
      );
      return AdinnRecceApp(controller: controller, live: LiveServices.create());
    },
  ));
  StartupLog.mark('runApp');
}
