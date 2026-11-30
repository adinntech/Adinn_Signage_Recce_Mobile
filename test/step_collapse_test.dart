import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/board/board_editor_screen.dart';
import 'package:signage_recce/state/app_controller.dart';

void _phone(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width * 3, 800 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Widget _host(AppController c, Widget child) =>
    ChangeNotifierProvider<AppController>.value(
      value: c,
      child: MaterialApp(theme: AppTheme.light(), home: child),
    );

Future<AppController> _controller() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin('5678');
  return c;
}

/// Tap the heading text of step [i].
Future<void> _heading(WidgetTester tester, String title) async {
  final f = find.text(title);
  await tester.ensureVisible(f.first);
  await tester.pumpAndSettle();
  await tester.tap(f.first);
  await tester.pumpAndSettle();
}

void main() {
  for (final w in [320.0, 360.0, 400.0]) {
    testWidgets('Board Details expands, collapses fully and reopens with its '
        'values (${w.toInt()}dp)', (tester) async {
      _phone(tester, w);
      final c = await _controller();
      final b = c.addBoard('s_lakshmi')..mediaCode = SignageCatalog.clearAcrylic;
      await tester.pumpWidget(
        _host(
          c,
          BoardEditorScreen(
            shopId: 's_lakshmi',
            boardId: b.id,
            initialStep: BoardEditorScreen.boardDetailsStep,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('board_name')), findsOneWidget);

      await tester.enterText(find.byKey(const Key('board_width')), '6');
      await tester.enterText(find.byKey(const Key('board_height')), '3');
      await tester.pumpAndSettle();
      expect(b.width, 6);

      // Tap the open heading: the whole body AND its Next / Back buttons go.
      await _heading(tester, 'Board Details');
      expect(find.byKey(const Key('board_name')), findsNothing);
      expect(find.byKey(const Key('board_width')), findsNothing);
      expect(find.byKey(const Key('step_next_1')), findsNothing);
      expect(find.byKey(const Key('step_back_1')), findsNothing);
      // The collapse is presentation only.
      expect(b.width, 6);
      expect(b.height, 3);

      // Tap again: fully expanded with the entered values restored.
      await _heading(tester, 'Board Details');
      expect(find.byKey(const Key('board_name')), findsOneWidget);
      expect(find.byKey(const Key('step_next_1')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('board_width')))
            .controller!
            .text,
        '6',
      );
      expect(b.width, 6);
    });
  }

  testWidgets('rapid heading taps stay consistent; another heading opens it', (
    tester,
  ) async {
    _phone(tester, 360);
    final c = await _controller();
    final b = c.addBoard('s_lakshmi')..mediaCode = SignageCatalog.clearAcrylic;
    await tester.pumpWidget(
      _host(
        c,
        BoardEditorScreen(
          shopId: 's_lakshmi',
          boardId: b.id,
          initialStep: BoardEditorScreen.boardDetailsStep,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final head = find.text('Board Details').first;
    // 3 taps without settling = collapse, expand, collapse.
    await tester.tap(head);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.tap(head);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.tap(head);
    await tester.pumpAndSettle();
    // Whatever the tap timing, the section is either fully open or fully
    // closed - never partial content, stray buttons or both states at once.
    final open = find.byKey(const Key('board_name')).evaluate().isNotEmpty;
    expect(
      find.byKey(const Key('step_next_1')).evaluate().isNotEmpty,
      open,
      reason: 'Next/Back belong to an expanded section only',
    );
    // One more (settled) tap flips it.
    await _heading(tester, 'Board Details');
    expect(find.byKey(const Key('board_name')).evaluate().isNotEmpty, !open);
    expect(find.byKey(const Key('step_next_1')).evaluate().isNotEmpty, !open);

    // Another heading opens ITS section (existing navigation behaviour).
    await _heading(tester, 'Installation Type');
    expect(
      tester.widget<Stepper>(find.byType(Stepper)).currentStep,
      BoardEditorScreen.installationStep,
    );
    expect(find.byKey(const Key('step_next_2')), findsOneWidget);
    // Going back to the collapsed one shows it expanded, not stale/empty.
    await _heading(tester, 'Board Details');
    expect(find.byKey(const Key('board_name')), findsOneWidget);
  });
}
