import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'app.dart';
import 'data/storage/local_store.dart';
import 'data/storage/media_storage.dart';
import 'state/app_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController(
    // dart:io has no real filesystem on web, so drafts never persisted
    // there; browser storage keeps web usable for quick preview/testing.
    store: kIsWeb ? PrefsLocalStore() : FileLocalStore(),
    media: MediaStorage(),
  );
  runApp(AdinnRecceApp(controller: controller));
}
