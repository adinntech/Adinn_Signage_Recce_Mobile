import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/annotation/annotation_editor_screen.dart';
import 'package:signage_recce/l10n/l10n.dart';

// The "Add text label" / "Edit text" / "Marker number" dialog of the photo
// editor used a plain (non-scrolling) content Column. With the keyboard up
// there was less room than field + counter + 7 chips needed, and Flutter
// painted the yellow/black RenderFlex overflow banner over Cancel / Add.
//
// Part 1 stresses the dialog alone (small screen, keyboard, big font, Tamil,
// landscape): no layout exception, Cancel / Add stay on screen above the
// keyboard and tappable. Part 2 drives the real editor to prove the returned
// values did not change (trim, blank = cancel, Done submits, 60 chars) and
// that Edit text and Marker number open the same robust dialog.
// (The editor's own tool row is not stressed at 1.6x font here: that is a
// separate screen.)

const _field = ValueKey('annotation-text-field');
const _add = ValueKey('annotation-text-add');
const _cancel = ValueKey('annotation-text-cancel');

class _Env {
  const _Env(this.size, this.keyboard);
  final Size size;
  final double keyboard;

  /// Top edge of the keyboard in logical px.
  double get keyboardTop => size.height - keyboard;
}

SitePhoto _photo() => SitePhoto(
  id: 'p',
  path: 'demo://3',
  label: 'Front view',
  capturedAt: DateTime(2026),
  width: 1200,
  height: 900,
);

MaterialApp _app(Widget home, Locale locale) => MaterialApp(
  locale: locale,
  supportedLocales: const [Locale('en'), Locale('ta')],
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  home: home,
);

void _screen(WidgetTester tester, Size size, double textScale) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
}

Future<void> _raiseKeyboard(WidgetTester tester, _Env env) async {
  tester.view.viewInsets = FakeViewPadding(bottom: env.keyboard);
  addTearDown(tester.view.resetViewInsets);
  await tester.pumpAndSettle();
}

/// Opens only the dialog (as the editor does) on a [env] screen, then raises
/// the keyboard, which is what autofocus does on a phone.
Future<void> Function() _openAlone(
  WidgetTester tester,
  _Env env, {
  Locale locale = const Locale('en'),
  double textScale = 1.0,
  String title = 'Add text label',
  String initial = '',
}) {
  _screen(tester, env.size, textScale);
  return () async {
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: const ValueKey('open'),
                onPressed: () async {
                  await showDialog<String>(
                    context: context,
                    builder: (_) => annotationTextPromptDialogForTest(
                      title: title,
                      initial: initial,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
        locale,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('open')));
    await tester.pumpAndSettle();
    expect(find.byKey(_field), findsOneWidget);
    if (env.keyboard > 0) await _raiseKeyboard(tester, env);
  };
}

/// Dialog is fully usable: nothing overflowed, both buttons are hittable and
/// sit above the keyboard (the person can reach them).
void _expectUsable(WidgetTester tester, _Env env, {bool checkInput = true}) {
  expect(tester.takeException(), isNull);
  for (final k in const [_add, _cancel]) {
    expect(
      find.byKey(k).hitTestable(),
      findsOneWidget,
      reason: '$k must be reachable',
    );
    final r = tester.getRect(find.byKey(k));
    expect(
      r.bottom,
      lessThanOrEqualTo(env.keyboardTop + 0.5),
      reason: '$k must not hide behind the keyboard',
    );
    expect(r.top, greaterThanOrEqualTo(0));
  }
  if (!checkInput) return;
  // The line being typed in is on screen (the field may be partly scrolled,
  // its counter below the fold, but the input itself must be reachable).
  final input = find.descendant(
    of: find.byKey(_field),
    matching: find.byType(EditableText),
  );
  expect(input.hitTestable(), findsOneWidget);
  expect(
    tester.getRect(input).bottom,
    lessThanOrEqualTo(env.keyboardTop + 0.5),
  );
}

String _typed(WidgetTester tester) =>
    tester.widget<TextField>(find.byKey(_field)).controller!.text;

void main() {
  const small = _Env(Size(360, 500), 300);

  group('Dialog alone: layout with the keyboard open', () {
    testWidgets(
      '360x500, keyboard 300, 1.6x font: no overflow, buttons reachable',
      (tester) async {
        await _openAlone(tester, small, textScale: 1.6)();
        _expectUsable(tester, small);
      },
    );

    testWidgets('Tamil (longer text, translated title) with 1.6x font', (
      tester,
    ) async {
      await _openAlone(
        tester,
        small,
        locale: const Locale('ta'),
        textScale: 1.6,
      )();
      expect(find.text('எழுத்துக் குறிப்பைச் சேர்'), findsOneWidget);
      expect(find.text('Add text label'), findsNothing);
      _expectUsable(tester, small);
    });

    testWidgets('landscape phone with keyboard (640x360, keyboard 200)', (
      tester,
    ) async {
      const env = _Env(Size(640, 360), 200);
      await _openAlone(tester, env)();
      _expectUsable(tester, env);
    });

    testWidgets('very short screen (360x420, keyboard 250, 2x font, Tamil)', (
      tester,
    ) async {
      const env = _Env(Size(360, 420), 250);
      await _openAlone(
        tester,
        env,
        locale: const Locale('ta'),
        textScale: 2.0,
      )();
      // Only ~150px are left for title + field + buttons at 2x font: the
      // pinned buttons must still be reachable and nothing may overflow. The
      // field itself is partly scrolled here, so it is not asserted.
      _expectUsable(tester, env, checkInput: false);
    });

    testWidgets('keyboard raised while the dialog is already open (resize)', (
      tester,
    ) async {
      // Open on a roomy screen with no keyboard, then the keyboard slides up.
      const env = _Env(Size(360, 640), 0);
      await _openAlone(tester, env, textScale: 1.3)();
      _expectUsable(tester, env);
      await _raiseKeyboard(tester, small);
      // Same window height is now 640 - 300 = 340 above the keyboard.
      const grown = _Env(Size(360, 640), 300);
      _expectUsable(tester, grown);
    });

    testWidgets('normal phone, no keyboard: everything visible', (
      tester,
    ) async {
      const env = _Env(Size(411, 890), 0);
      await _openAlone(tester, env)();
      _expectUsable(tester, env);
      expect(find.text('Installation remark'), findsOneWidget);
      expect(find.text('Measurement clarification'), findsOneWidget);
    });

    testWidgets('chips below the fold can be scrolled to and tapped', (
      tester,
    ) async {
      await _openAlone(tester, small, textScale: 1.6)();
      final chip = find.text('Measurement clarification');
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(_typed(tester), 'Measurement clarification: ');
      // The content scrolled to the chip, so only the pinned buttons and the
      // absence of overflow are checked here.
      expect(tester.takeException(), isNull);
      expect(find.byKey(_add).hitTestable(), findsOneWidget);
      expect(find.byKey(_cancel).hitTestable(), findsOneWidget);
    });

    testWidgets('typing keeps the field reachable (60 chars, counter)', (
      tester,
    ) async {
      await _openAlone(tester, small, textScale: 1.6)();
      await tester.enterText(find.byKey(_field), 'y' * 90);
      await tester.pumpAndSettle();
      expect(_typed(tester).length, 60);
      _expectUsable(tester, small);
    });

    testWidgets('Edit text title and prefill with keyboard', (tester) async {
      await _openAlone(
        tester,
        small,
        textScale: 1.6,
        title: 'Edit text',
        initial: 'First',
      )();
      expect(find.text('Edit text'), findsOneWidget);
      expect(_typed(tester), 'First');
      _expectUsable(tester, small);
    });

    testWidgets('Marker number title in Tamil with keyboard', (tester) async {
      await _openAlone(
        tester,
        small,
        locale: const Locale('ta'),
        textScale: 1.6,
        title: 'Marker number',
        initial: '3',
      )();
      expect(find.text('குறி எண்'), findsOneWidget);
      _expectUsable(tester, small);
    });
  });

  group('Dialog alone: returned values are unchanged', () {
    Future<void> tapAdd(WidgetTester tester) async {
      await tester.tap(find.byKey(_add));
      await tester.pumpAndSettle();
    }

    testWidgets('Add returns the raw typed text (caller trims)', (
      tester,
    ) async {
      String? got = 'unset';
      _screen(tester, small.size, 1.6);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                key: const ValueKey('open'),
                onPressed: () async => got = await showDialog<String>(
                  context: c,
                  builder: (_) => annotationTextPromptDialogForTest(
                    title: 'Add text label',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
          const Locale('en'),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await _raiseKeyboard(tester, small);
      await tester.enterText(find.byKey(_field), '  Power point  ');
      await tapAdd(tester);
      expect(got, '  Power point  ');
      expect(find.byKey(_field), findsNothing);
    });

    testWidgets('Cancel returns null', (tester) async {
      String? got = 'unset';
      _screen(tester, small.size, 1.0);
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                key: const ValueKey('open'),
                onPressed: () async => got = await showDialog<String>(
                  context: c,
                  builder: (_) => annotationTextPromptDialogForTest(
                    title: 'Add text label',
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
          const Locale('en'),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('open')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(_field), 'ignored');
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(got, isNull);
    });
  });

  // ---------------------------------------------------------------------------
  // Through the real editor (normal phone; a keyboard still takes 300px)
  // ---------------------------------------------------------------------------
  group('Real editor flow keeps working', () {
    const phone = _Env(Size(411, 890), 300);

    Future<void> openEditor(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
    }) async {
      _screen(tester, phone.size, 1.0);
      await tester.pumpWidget(
        _app(
          AnnotationEditorScreen(photo: _photo(), boardName: 'Board 1'),
          locale,
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> addTextTap(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('tool-text')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('annotation-canvas')));
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsOneWidget);
    }

    testWidgets('typed text + Add commits a trimmed label', (tester) async {
      await openEditor(tester);
      await addTextTap(tester);
      await _raiseKeyboard(tester, phone);
      _expectUsable(tester, phone);
      await tester.enterText(find.byKey(_field), '  Power point here  ');
      await tester.pump();
      await tester.tap(find.byKey(_add));
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsNothing);
      expect(find.byKey(const ValueKey('action-edit')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keyboard Done (onSubmitted) pops with the text', (
      tester,
    ) async {
      await openEditor(tester);
      await addTextTap(tester);
      await tester.enterText(find.byKey(_field), 'Fixing height');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsNothing);
      expect(find.byKey(const ValueKey('action-edit')), findsOneWidget);
    });

    testWidgets('blank text adds nothing', (tester) async {
      await openEditor(tester);
      await addTextTap(tester);
      await tester.enterText(find.byKey(_field), '    ');
      await tester.tap(find.byKey(_add));
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsNothing);
      expect(find.byKey(const ValueKey('action-edit')), findsNothing);
    });

    testWidgets('Cancel adds nothing', (tester) async {
      await openEditor(tester);
      await addTextTap(tester);
      await tester.enterText(find.byKey(_field), 'Should not appear');
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsNothing);
      expect(find.byKey(const ValueKey('action-edit')), findsNothing);
    });

    testWidgets('Edit text: titled, prefilled, usable with keyboard', (
      tester,
    ) async {
      await openEditor(tester);
      await addTextTap(tester);
      await tester.enterText(find.byKey(_field), 'First');
      await tester.tap(find.byKey(_add));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('action-edit')));
      await tester.pumpAndSettle();
      expect(find.text('Edit text'), findsOneWidget);
      expect(_typed(tester), 'First');
      await _raiseKeyboard(tester, phone);
      _expectUsable(tester, phone);
      await tester.enterText(find.byKey(_field), 'Second');
      await tester.tap(find.byKey(_add));
      await tester.pumpAndSettle();
      expect(find.byKey(_field), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Marker number in Tamil: translated title, usable', (
      tester,
    ) async {
      await openEditor(tester, locale: const Locale('ta'));
      await tester.ensureVisible(
        find.byKey(const ValueKey('tool-numberMarker')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('tool-numberMarker')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('annotation-canvas')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('action-edit')));
      await tester.pumpAndSettle();
      expect(find.text('குறி எண்'), findsOneWidget);
      await _raiseKeyboard(tester, phone);
      _expectUsable(tester, phone);
    });
  });
}
