import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_config.dart';
import 'package:signage_recce/core/network/dio_client.dart';
import 'package:signage_recce/features/live_auth/presentation/live_auth_widgets.dart';
import 'package:signage_recce/features/live_recce/presentation/change_server_sheet.dart';

Widget _host(Widget child) => MaterialApp(home: child);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ApiConfig.debugSet(null);
    serverCheckOverride = null;
  });
  tearDown(() => serverCheckOverride = null);

  group('normalize', () {
    test('adds the API path once, trims, drops extra slashes, keeps scheme / port / meaningful base path', () {
      expect(normalizeServerUrl('http://192.168.1.57:4000/'), 'http://192.168.1.57:4000/api/v1');
      expect(normalizeServerUrl('  192.168.1.57:4000  '), 'http://192.168.1.57:4000/api/v1');
      expect(normalizeServerUrl('http://192.168.1.57:4000/api/v1'), 'http://192.168.1.57:4000/api/v1');
      expect(normalizeServerUrl('http://192.168.1.57:4000/api/v1/'), 'http://192.168.1.57:4000/api/v1');
      expect(normalizeServerUrl('http://h:4000///'), 'http://h:4000/api/v1');
      expect(normalizeServerUrl('https://recce.example.com'), 'https://recce.example.com/api/v1');
      expect(normalizeServerUrl('https://example.com/adinn'), 'https://example.com/adinn/api/v1');
    });
    test('refuses bad input', () {
      for (final bad in ['', '   ', 'ftp://h', 'http://', 'http://h:0', 'http://h:99999', 'http://h:abc', 'http://300.1.1.1', 'http://1.2.3', 'a b', 'http://u:p@h', 'http://h?x=1', 'http://h#f', 'javascript:alert(1)']) {
        expect(normalizeServerUrl(bad), isNull, reason: bad);
        expect(serverUrlProblem(bad), isNotNull, reason: bad);
      }
    });
  });

  group('config', () {
    test('apply persists, load restores, a corrupt saved value falls back to the default', () async {
      final def = ApiConfig.baseUrl;
      await ApiConfig.apply('http://10.0.0.5:4000/api/v1');
      expect(ApiConfig.baseUrl, 'http://10.0.0.5:4000/api/v1');
      expect(ApiConfig.displayUrl, 'http://10.0.0.5:4000');
      ApiConfig.debugSet(null);
      await ApiConfig.load();
      expect(ApiConfig.baseUrl, 'http://10.0.0.5:4000/api/v1');
      SharedPreferences.setMockInitialValues({'server_base_url': 'not a url'});
      ApiConfig.debugSet(null);
      await ApiConfig.load();
      expect(ApiConfig.baseUrl, def);
      await expectLater(ApiConfig.apply('ftp://x'), throwsArgumentError);
    });

    test('an existing client follows the configured server on its next request', () async {
      final seen = <String>[];
      final dio = createPlainDio();
      dio.httpClientAdapter = _Recorder(seen);
      await dio.get<dynamic>('/health');
      ApiConfig.debugSet('http://10.0.0.9:4000/api/v1');
      await dio.get<dynamic>('/health');
      expect(seen, ['${ApiConfig.baseUrl.replaceFirst('10.0.0.9:4000', '192.168.1.57:4000')}/health'.replaceAll('http://10.0.0.9:4000', 'http://192.168.1.57:4000'), 'http://10.0.0.9:4000/api/v1/health']);
    });
  });

  group('popup', () {
    Future<void> open(WidgetTester t) async {
      await t.pumpWidget(_host(const LiveAuthScaffold(title: 'Welcome back', showServer: true, child: SizedBox())));
      await t.tap(find.byKey(const ValueKey('server-icon')));
      await t.pumpAndSettle();
    }

    testWidgets('login frame shows the server icon at the top right and opens the popup with the current address', (t) async {
      await open(t);
      expect(find.text('Change Server'), findsOneWidget);
      expect(find.text('Save & Apply'), findsOneWidget);
      expect(find.text('Enter the backend IP or base URL to connect the app.'), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(const ValueKey('server-url'))).controller!.text, ApiConfig.displayUrl);
      Navigator.of(t.element(find.byKey(const ValueKey('server-save')))).pop();
      await t.pumpAndSettle();
    });

    testWidgets('screens without showServer have no server icon', (t) async {
      await t.pumpWidget(_host(const LiveAuthScaffold(title: 'Register', child: SizedBox())));
      expect(find.byKey(const ValueKey('server-icon')), findsNothing);
    });

    testWidgets('invalid address: message, no request, nothing saved', (t) async {
      var calls = 0;
      serverCheckOverride = (_) async { calls++; return null; };
      await open(t);
      await t.enterText(find.byKey(const ValueKey('server-url')), 'ftp://bad');
      await t.tap(find.byKey(const ValueKey('server-save')));
      await t.pump();
      expect(find.byKey(const ValueKey('server-error')), findsOneWidget);
      expect(calls, 0);
      expect(ApiConfig.isCustom, isFalse);
    });

    testWidgets('unreachable server: error shown, popup stays open, nothing saved', (t) async {
      serverCheckOverride = (_) async => 'Unable to connect to this server. Please check the IP address, network and server status.';
      await open(t);
      await t.enterText(find.byKey(const ValueKey('server-url')), 'http://10.1.1.1:4000');
      await t.tap(find.byKey(const ValueKey('server-save')));
      await t.pumpAndSettle();
      expect(find.textContaining('Unable to connect'), findsOneWidget);
      expect(find.text('Change Server'), findsOneWidget);
      expect(ApiConfig.isCustom, isFalse);
    });

    testWidgets('reachable server (signed out): saved, popup closes, one check even after a double tap', (t) async {
      final checked = <String>[];
      serverCheckOverride = (b) async { checked.add(b); await Future<void>.delayed(const Duration(milliseconds: 50)); return null; };
      await open(t);
      await t.enterText(find.byKey(const ValueKey('server-url')), 'http://10.1.1.1:4000/');
      await t.tap(find.byKey(const ValueKey('server-save')));
      await t.pump();
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('server-save'))).onPressed, isNull); // busy: no second tap
      await t.pumpAndSettle();
      expect(checked, ['http://10.1.1.1:4000/api/v1']);
      expect(ApiConfig.baseUrl, 'http://10.1.1.1:4000/api/v1');
      expect(find.text('Change Server'), findsNothing);
      expect((await SharedPreferences.getInstance()).getString('server_base_url'), 'http://10.1.1.1:4000/api/v1');
    });

    testWidgets('Cancel closes without a check or a change', (t) async {
      var calls = 0;
      serverCheckOverride = (_) async { calls++; return null; };
      await open(t);
      await t.enterText(find.byKey(const ValueKey('server-url')), 'http://10.2.2.2:4000');
      await t.tap(find.byKey(const ValueKey('server-cancel')));
      await t.pumpAndSettle();
      expect(find.text('Change Server'), findsNothing);
      expect(calls, 0);
      expect(ApiConfig.isCustom, isFalse);
    });
  });
}

class _Recorder implements HttpClientAdapter {
  _Recorder(this.seen);
  final List<String> seen;
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<List<int>>? s, Future<void>? c) async {
    seen.add(o.uri.toString());
    return ResponseBody.fromString('{}', 200, headers: {Headers.contentTypeHeader: ['application/json']});
  }
}
