import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

/// Configuration of the live backend. Order: server chosen in the app (Change Server, saved on the phone) ->
/// `--dart-define=API_BASE_URL=https://host/api/v1` -> the built-in default. A physical phone needs the LAN address of the PC.
class ApiConfig {
  const ApiConfig._();

  static const String _override = String.fromEnvironment('API_BASE_URL');
  static const String _prefsKey = 'server_base_url';
  static const String apiPath = '/api/v1';
  static String? _custom;

  static String get baseUrl {
    final c = _custom;
    if (c != null) return c;
    if (_override.isNotEmpty) return _override;
    return 'https://adinn-signage-backends.onrender.com$apiPath';
  }

  /// True while a server chosen in the app is in use.
  static bool get isCustom => _custom != null;

  /// Reads the saved server. A missing or corrupt value keeps the default (nothing is switched silently).
  static Future<void> load() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_prefsKey);
      _custom = saved == null ? null : normalizeServerUrl(saved);
    } catch (_) {
      _custom = null;
    }
  }

  /// Saves and uses [normalized] (a value returned by [normalizeServerUrl]). Callers check the server first.
  static Future<void> apply(String normalized) async {
    final n = normalizeServerUrl(normalized);
    if (n == null) throw ArgumentError('Invalid server URL');
    await (await SharedPreferences.getInstance()).setString(_prefsKey, n);
    _custom = n;
  }

  /// Back to the built-in default / dart-define server.
  static Future<void> reset() async {
    await (await SharedPreferences.getInstance()).remove(_prefsKey);
    _custom = null;
  }

  @visibleForTesting
  static void debugSet(String? v) => _custom = v;

  /// What the person sees and edits: the server address without the API path.
  static String get displayUrl => baseUrl.endsWith(apiPath) ? baseUrl.substring(0, baseUrl.length - apiPath.length) : baseUrl;

  /// Sent with every photo so reviewers know which build captured it.
  static const String appLabel = 'Adinn Recce 1.0';
}

/// Why an entered address was refused (null = fine).
String? serverUrlProblem(String input) {
  final s = input.trim();
  if (s.isEmpty) return 'Enter the server address.';
  if (RegExp(r'\s').hasMatch(s)) return 'The address cannot contain spaces.';
  final hasScheme = s.contains('://');
  final uri = Uri.tryParse(hasScheme ? s : 'http://$s');
  if (uri == null) return 'This is not a valid address.';
  if (uri.scheme != 'http' && uri.scheme != 'https') return 'Only http:// or https:// addresses are supported.';
  if (uri.host.isEmpty) return 'The address has no host name or IP.';
  if (uri.userInfo.isNotEmpty) return 'Remove the user name / password from the address.';
  if (uri.hasQuery || uri.hasFragment) return 'Remove the ? or # part from the address.';
  final colon = RegExp(r'^[a-z]+://[^/]*:(\d*)(/|$)', caseSensitive: false).firstMatch(hasScheme ? s : 'http://$s');
  if (colon != null) {
    final p = int.tryParse(colon.group(1)!);
    if (p == null || p < 1 || p > 65535) return 'The port must be a number from 1 to 65535.';
  }
  final host = uri.host;
  if (RegExp(r'^[0-9.]+$').hasMatch(host) && !RegExp(r'^(\d{1,3})(\.\d{1,3}){3}$').hasMatch(host)) return 'This is not a valid IP address.';
  if (RegExp(r'^(\d{1,3})(\.\d{1,3}){3}$').hasMatch(host) && host.split('.').any((o) => int.parse(o) > 255)) return 'This is not a valid IP address.';
  return null;
}

/// The API base the app calls (`scheme://host[:port][/base]/api/v1`), or null when [input] is not acceptable. A missing scheme means http;
/// the API path is added once (never `/api/v1/api/v1`, never a double slash).
String? normalizeServerUrl(String input) {
  if (serverUrlProblem(input) != null) return null;
  final s = input.trim();
  final uri = Uri.parse(s.contains('://') ? s : 'http://$s');
  var path = uri.path.replaceAll(RegExp(r'/+'), '/');
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  if (!path.endsWith(ApiConfig.apiPath)) path = '$path${ApiConfig.apiPath}';
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: path).toString();
}
