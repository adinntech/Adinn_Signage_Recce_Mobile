import 'package:flutter/widgets.dart';

/// What a shop that comes from the server (not from the device's own demo data) lets the usual screens do. The screens only know
/// this small interface; the real work (saving the draft, uploading photos, submitting) is done by the live recce controllers.
abstract class LiveShopLink {
  /// "Add media type" on a server shop: the multi-select "Add boards" screen (several media types, quantity and size of each, one
  /// numbered board per unit, saved on the server in one go). Returns the ids of the boards that were added (empty = cancelled).
  Future<List<String>> addBoardsFlow(BuildContext context);

  /// The local copy of the shop was edited: the link copies what changed to the server's draft (soon, in one go).
  void localChanged();

  /// Saves the draft on the server now. Returns the server's error text, or null.
  Future<String?> saveDraft();

  /// Submits the shop to the server. Returns the problems to show (local checks or the server's text), or an empty list
  /// when it went through; [version] is set on success.
  Future<LiveSubmitResult> submit(String remarks);
}

class LiveSubmitResult {
  const LiveSubmitResult({this.problems = const [], this.version});
  final List<String> problems;
  final int? version;
  bool get ok => problems.isEmpty;
}
