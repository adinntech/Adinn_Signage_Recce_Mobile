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
    final b = Map<String, dynamic>.from(o.data is String ? jsonDecode(o.data as String) as Map : o.data as Map);
    bodies.add(b);
    const json = {Headers.contentTypeHeader: ['application/json']};
    if (refuseVersion && b.containsKey('trackingConfigVersion')) {
      return ResponseBody.fromString(jsonEncode({'success': false, 'error': {'code': 'VALIDATION_ERROR', 'message': 'Invalid input', 'details': [{'code': 'unrecognized_keys', 'keys': ['trackingConfigVersion']}]}}), 422, headers: json);
    }
    return ResponseBody.fromString(jsonEncode({'success': true, 'data': {'projectId': 'p1', 'lifecycle': 'ACTIVE', 'sessionState': 'IN_PROGRESS'}}), 200, headers: json);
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
}
