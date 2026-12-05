import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/presentation/capture_flow.dart';
import 'package:signage_recce/features/photos/photo_confirm.dart';
import 'package:signage_recce/l10n/l10n.dart';

// 1x1 PNG.
final _png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

/// Opens [captureConfirmedSitePhoto] from a button with a fake camera (tests cannot run the real one).
class _Host extends StatefulWidget {
  const _Host({required this.dir, this.cancelAt = const {}});
  final Directory dir;

  /// Camera calls (1-based) where the person closes the camera instead of taking a picture.
  final Set<int> cancelAt;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final shots = <File>[];
  XFile? result;
  var finished = 0;
  var calls = 0;

  Future<XFile?> _camera(BuildContext _) async {
    calls++;
    if (widget.cancelAt.contains(calls)) return null;
    final f = File('${widget.dir.path}/shot_$calls.png')..writeAsBytesSync(_png);
    shots.add(f);
    return XFile(f.path);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            key: const Key('open'),
            onPressed: () async {
              final r = await captureConfirmedSitePhoto(context, boardName: 'GSB Single 02', shooter: _camera);
              setState(() {
                result = r;
                finished++;
              });
            },
            child: const Text('open'),
          ),
        ),
      );
}

Future<_HostState> _start(WidgetTester t, Directory dir, {Set<int> cancelAt = const {}, Locale? locale}) async {
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: AppTheme.light(),
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [AppLocalizations.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
    home: _Host(dir: dir, cancelAt: cancelAt),
  ));
  await t.tap(find.byKey(const Key('open')));
  await t.pumpAndSettle();
  return t.state<_HostState>(find.byType(_Host, skipOffstage: false));
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('photo_confirm_'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  testWidgets('capture opens the preview with the board name, the picture, Retake and OK', (t) async {
    final host = await _start(t, dir);
    expect(find.text('Photo Preview'), findsOneWidget);
    expect(find.text('GSB Single 02'), findsOneWidget);
    expect(find.text('Is this photo clear?'), findsOneWidget);
    expect(find.byKey(const Key('photo-confirm-retake')), findsOneWidget);
    expect(find.byKey(const Key('photo-confirm-ok')), findsOneWidget);
    expect(host.finished, 0, reason: 'nothing is accepted before OK');
  });

  testWidgets('OK returns exactly that picture', (t) async {
    final host = await _start(t, dir);
    await t.tap(find.byKey(const Key('photo-confirm-ok')));
    await t.pumpAndSettle();
    expect(host.finished, 1);
    expect(host.result?.path, host.shots.single.path);
    expect(host.shots.single.existsSync(), isTrue, reason: 'the accepted original is kept');
    expect(host.calls, 1);
  });

  testWidgets('Retake twice then OK: camera opens again each time, only the last picture survives', (t) async {
    final host = await _start(t, dir);
    for (var i = 0; i < 2; i++) {
      await t.tap(find.byKey(const Key('photo-confirm-retake')));
      await t.pumpAndSettle();
      expect(find.text('Photo Preview'), findsOneWidget, reason: 'preview again after every new capture');
    }
    expect(host.calls, 3);
    await t.tap(find.byKey(const Key('photo-confirm-ok')));
    await t.pumpAndSettle();
    expect(host.finished, 1);
    expect(host.result?.path, host.shots[2].path);
    expect(host.shots[0].existsSync(), isFalse, reason: 'discarded candidate deleted');
    expect(host.shots[1].existsSync(), isFalse, reason: 'discarded candidate deleted');
    expect(host.shots[2].existsSync(), isTrue);
  });

  testWidgets('Retake then the camera is closed: nothing is accepted and the rejected picture is gone', (t) async {
    final host = await _start(t, dir, cancelAt: {2});
    await t.tap(find.byKey(const Key('photo-confirm-retake')));
    await t.pumpAndSettle();
    expect(host.finished, 1);
    expect(host.result, isNull);
    expect(host.shots.single.existsSync(), isFalse);
  });

  testWidgets('close button and Android Back discard the candidate and accept nothing', (t) async {
    var host = await _start(t, dir);
    await t.tap(find.byKey(const Key('photo-confirm-close')));
    await t.pumpAndSettle();
    expect(host.result, isNull);
    expect(host.shots.single.existsSync(), isFalse);

    await t.tap(find.byKey(const Key('open')));
    await t.pumpAndSettle();
    host = t.state<_HostState>(find.byType(_Host, skipOffstage: false));
    final NavigatorState nav = t.state(find.byType(Navigator));
    await nav.maybePop(); // what Android Back does
    await t.pumpAndSettle();
    expect(host.result, isNull);
    expect(host.shots.last.existsSync(), isFalse);
    expect(find.byKey(const Key('open')), findsOneWidget, reason: 'back on the screen that started the capture');
  });

  testWidgets('rapid OK taps accept once and never pop the screen behind', (t) async {
    final host = await _start(t, dir);
    final ok = find.byKey(const Key('photo-confirm-ok'));
    await t.tap(ok);
    await t.tap(ok, warnIfMissed: false);
    await t.tap(ok, warnIfMissed: false);
    await t.pumpAndSettle();
    expect(host.finished, 1);
    expect(host.calls, 1);
    expect(find.byKey(const Key('open')), findsOneWidget, reason: 'the host screen is still there');
  });

  testWidgets('Retake and OK in the same instant: only the first action runs', (t) async {
    final host = await _start(t, dir);
    await t.tap(find.byKey(const Key('photo-confirm-retake')));
    await t.tap(find.byKey(const Key('photo-confirm-ok')), warnIfMissed: false);
    await t.pumpAndSettle();
    expect(host.finished, 0, reason: 'OK was ignored: the second preview is open for the new picture');
    expect(host.calls, 2);
    expect(find.text('Photo Preview'), findsOneWidget);
    expect(host.shots[0].existsSync(), isFalse);
  });

  testWidgets('Tamil: predefined labels are translated', (t) async {
    await _start(t, dir, locale: const Locale('ta'));
    expect(find.text('புகைப்பட முன்னோட்டம்'), findsOneWidget);
    expect(find.text('இந்தப் புகைப்படம் தெளிவாக உள்ளதா?'), findsOneWidget);
    expect(find.text('தொடர்வதற்கு முன் எடுத்த புகைப்படத்தைச் சரிபார்க்கவும்.'), findsOneWidget);
    expect(find.text('மீண்டும் எடுக்கவும்'), findsOneWidget);
    expect(find.text('சரி'), findsOneWidget);
    expect(find.text('GSB Single 02'), findsOneWidget, reason: 'board name is user content: never translated');
  });

  group('live capture preview (GPS shot): same Retake / OK for every angle', () {
    for (final angle in boardPhotoCategories) {
      testWidgets('${angle.key}: Photo Preview, angle name, Retake and OK; OK and Retake return one decision each', (t) async {
        t.view.physicalSize = const Size(1080, 2400);
        t.view.devicePixelRatio = 3;
        addTearDown(t.view.reset);
        Object? result = 'open';
        await t.pumpWidget(MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('go'),
                onPressed: () async => result = await Navigator.of(ctx).push<Object?>(MaterialPageRoute(
                  builder: (_) => capturePreviewForTest(
                    photo: CapturedPhoto(path: '/none/x.jpg', lat: 13.04, lng: 80.23, accuracy: 8, capturedAt: DateTime.utc(2026, 12, 5)),
                    label: angle.label,
                  ),
                )),
                child: const Text('go'),
              ),
            ),
          ),
        ));
        await t.tap(find.byKey(const Key('go')));
        await t.pumpAndSettle();
        expect(find.text('Photo Preview'), findsOneWidget);
        expect(find.text(angle.label), findsOneWidget);
        expect(find.text('Retake'), findsOneWidget);
        expect(find.text('OK'), findsOneWidget);
        final ok = find.byKey(const Key('preview-use'));
        await t.tap(ok);
        await t.tap(ok, warnIfMissed: false); // a second tap must not pop the host
        await t.pumpAndSettle();
        expect((result as dynamic).choice.toString(), '_PreviewChoice.use');
        expect(find.byKey(const Key('go')), findsOneWidget);
      });
    }
  });
}
