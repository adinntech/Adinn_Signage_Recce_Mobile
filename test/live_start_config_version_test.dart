import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';

/// F3 (2026-12-24): the app tells the server which tracking config version it runs at Start; the server decides the session version.
class _Server implements HttpClientAdapter {
  _Server(this.refuseVersion);
  final bool refuseVersion;
  final bodies = <Map<String, dynamic>>[];
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<List<int>>? s, Future<void>? c) async {
    final raw = o.data is FormData ? (o.data as FormData).fields.firstWhere((f) => f.key == 'meta').value : o.data;
    final b = Map<String, dynamic>.from(raw is String ? jsonDecode(raw) as Map : raw as Map);
    bodies.add(b);
    const json = {Headers.contentTypeHeader: ['application/json']};
    if (refuseVersion && b.containsKey('trackingConfigVersion')) {
      return ResponseBody.fromString(jsonEncode({'success': false, 'error': {'code': 'VALIDATION_ERROR', 'message': 'Invalid input', 'details': [{'code': 'unrecognized_keys', 'keys': ['trackingConfigVersion'], 'path': '', 'message': 'Unrecognized key: "trackingConfigVersion"'}]}}), 422, headers: json);
    }
    final lc = {'projectId': 'p1', 'lifecycle': 'ACTIVE', 'sessionState': 'IN_PROGRESS'};
    return ResponseBody.fromString(jsonEncode({'success': true, 'data': o.path.contains('/travel/') ? {'lifecycle': lc, 'travel': {'projectId': 'p1'}} : lc}), 200, headers: json);
  }
}

Future<_Server> _start(bool refuse) async {
  final srv = _Server(refuse);
  final dio = Dio(BaseOptions(baseUrl: 'http://test/api/v1'))..httpClientAdapter = srv;
  await RecceApi(dio).startProject('p1', idempotencyKey: 'start-key-1234', lat: 9.9, lng: 78.1, accuracy: 10, deviceId: 'dev-1');
  return srv;
}

void main() {
  test('Start sends the supported tracking config version (a capability, not a claim)', () async {
    final srv = await _start(false);
    expect(srv.bodies, hasLength(1));
    expect(srv.bodies.single['trackingConfigVersion'], RecceApi.supportedTrackingConfigVersion);
    expect(srv.bodies.single['deviceId'], 'dev-1');
  });

  test('an older server that refuses the field gets the same request once more without it (same idempotency key)', () async {
    final srv = await _start(true);
    expect(srv.bodies, hasLength(2));
    expect(srv.bodies.last.containsKey('trackingConfigVersion'), isFalse);
    expect(srv.bodies.last['idempotencyKey'], srv.bodies.first['idempotencyKey']);
  });

  test('travel Start (in-house) sends the same capability, and retries once without it on an older server', () async {
    for (final refuse in [false, true]) {
      final srv = _Server(refuse);
      final dio = Dio(BaseOptions(baseUrl: 'http://test/api/v1'))..httpClientAdapter = srv;
      await RecceApi(dio).travelStart('p1', idempotencyKey: 'travel-key-1234', mode: 'PUBLIC_TRANSPORT', lat: 9.9, lng: 78.1, accuracy: 10, deviceId: 'dev-1');
      expect(srv.bodies.first['trackingConfigVersion'], RecceApi.supportedTrackingConfigVersion);
      expect(srv.bodies, hasLength(refuse ? 2 : 1));
      if (refuse) {
        expect(srv.bodies.last.containsKey('trackingConfigVersion'), isFalse);
        expect(srv.bodies.last['idempotencyKey'], 'travel-key-1234');
      }
    }
  });
}
