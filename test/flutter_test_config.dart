import 'dart:async';

import 'package:signage_recce/core/utils/save_file.dart';
import 'package:signage_recce/data/models/evidence_policy.dart';

import 'support/fake_file_sink.dart';

/// Automated tests run in explicit demo / test evidence mode (fake file
/// paths, built-in demo photos). Tests of the production rule switch it off
/// themselves.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  EvidencePolicy.allowDemo = true;
  EvidencePolicy.checkFiles = false;
  // Saving a PDF never writes to the real disk, phone or browser in tests.
  FileSaver.sink = FakeFileSink();
  await testMain();
}
