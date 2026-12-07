import 'package:shared_preferences/shared_preferences.dart';

/// Remembers, per shop, the submitted version whose report PDF has not reached the server yet (so a closed app or a lost network
/// does not lose it). Only a version number: no report data, no token.
abstract interface class ReportMarks {
  Future<int?> get(String siteId);
  Future<void> set(String siteId, int version);
  Future<void> clear(String siteId);
}

class PrefsReportMarks implements ReportMarks {
  const PrefsReportMarks();

  static String _key(String siteId) => 'report_pending_$siteId';

  @override
  Future<int?> get(String siteId) async => (await SharedPreferences.getInstance()).getInt(_key(siteId));

  @override
  Future<void> set(String siteId, int version) async => (await SharedPreferences.getInstance()).setInt(_key(siteId), version);

  @override
  Future<void> clear(String siteId) async => (await SharedPreferences.getInstance()).remove(_key(siteId));
}
