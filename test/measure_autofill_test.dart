import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/annotation/annotation_editor_screen.dart';
import 'package:signage_recce/features/board/quantity_size_section.dart';
import 'package:signage_recce/features/gsb/gsb_view.dart';
import 'package:signage_recce/state/app_controller.dart';

SitePhoto _photo() => SitePhoto(
  id: 'p',
  path: 'demo://3',
  label: 'Front view',
  capturedAt: DateTime(2026),
  width: 1200,
  height: 900,
);

void _phone(WidgetTester tester) {
  addTearDown(tester.view.reset);
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
}

Future<void> _drawRect(WidgetTester tester) async {
  final tool = find.byKey(const ValueKey('tool-rectangle'));
  await tester.ensureVisible(tool);
  await tester.pumpAndSettle();
  await tester.tap(tool);
  await tester.pump();
  final centre = tester.getCenter(find.byKey(const ValueKey('annotation-canvas')));
  await tester.dragFrom(centre - const Offset(80, 30), const Offset(160, 60));
  await tester.pumpAndSettle();
}

String _text(WidgetTester tester, String key) =>
    tester.widget<TextFormField>(find.byKey(ValueKey(key))).controller!.text;

void main() {
  group('Signage measurement dialog fills the board size', () {
    testWidgets('same size for every board: filled even with no board linked', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditorScreen(
            photo: _photo(),
            boardName: 'NLB',
            units: const [
              AnnotationUnitOption(id: 'b_u1', label: 'NLB – Unit 01', width: 45, height: 30),
              AnnotationUnitOption(id: 'b_u2', label: 'NLB – Unit 02', width: 45, height: 30),
            ],
          ),
        ),
      );
      await _drawRect(tester);
      expect(find.text('Signage measurement'), findsOneWidget);
      expect(_text(tester, 'measure-width'), '45');
      expect(_text(tester, 'measure-height'), '30');
    });

    testWidgets('different sizes: nothing guessed, then each board brings its OWN size', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditorScreen(
            photo: _photo(),
            boardName: 'GSB',
            units: const [
              AnnotationUnitOption(id: 'b_u1', label: 'GSB – Unit 01', width: 8, height: 3),
              AnnotationUnitOption(id: 'b_u2', label: 'GSB – Unit 02', width: 10, height: 4),
            ],
          ),
        ),
      );
      await _drawRect(tester);
      expect(_text(tester, 'measure-width'), '');
      expect(_text(tester, 'measure-height'), '');

      Future<void> link(String label) async {
        await tester.tap(find.byKey(const ValueKey('measure-item')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await link('GSB – Unit 02');
      expect((_text(tester, 'measure-width'), _text(tester, 'measure-height')), ('10', '4'));
      await link('GSB – Unit 01');
      expect((_text(tester, 'measure-width'), _text(tester, 'measure-height')), ('8', '3'));
    });

    testWidgets('numbers the person typed are not replaced by another board size', (tester) async {
      _phone(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: AnnotationEditorScreen(
            photo: _photo(),
            boardName: 'GSB',
            units: const [
              AnnotationUnitOption(id: 'b_u1', label: 'GSB – Unit 01', width: 8, height: 3),
              AnnotationUnitOption(id: 'b_u2', label: 'GSB – Unit 02', width: 10, height: 4),
            ],
          ),
        ),
      );
      await _drawRect(tester);
      await tester.enterText(find.byKey(const ValueKey('measure-width')), '12');
      await tester.enterText(find.byKey(const ValueKey('measure-height')), '6');
      await tester.tap(find.byKey(const ValueKey('measure-item')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('GSB – Unit 02').last);
      await tester.pumpAndSettle();
      expect((_text(tester, 'measure-width'), _text(tester, 'measure-height')), ('12', '6'));
    });
  });

  testWidgets('a typed board size survives the board object being replaced by a fresh read', (tester) async {
    _phone(tester);
    final c = AppController(store: MemoryLocalStore());
    await c.init();
    c.loginWithPin('5678');
    final created = c.addBoard('s_lakshmi');
    final board = ValueNotifier<Board>(created);
    final w = TextEditingController();
    final h = TextEditingController();
    addTearDown(w.dispose);
    addTearDown(h.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppController>.value(
        value: c,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: ValueListenableBuilder<Board>(
                valueListenable: board,
                builder: (_, b, _) => QuantitySizeSection(
                  key: ValueKey('qty_${b.id}'),
                  shopId: 's_lakshmi',
                  board: b,
                  w: w,
                  h: h,
                  enabled: true,
                  onChanged: () => c.touchBoard('s_lakshmi', b),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(const Key('board_width')), '45');
    await tester.enterText(find.byKey(const Key('board_height')), '45');
    await tester.pump();
    expect((created.width, created.height), (45.0, 45.0));

    // The server's older copy replaces the board (it has no size yet).
    final fresh = Board.fromJson(created.toJson())
      ..width = null
      ..height = null;
    expect(fresh.hasSize, isFalse);
    board.value = fresh;
    await tester.pump();
    await tester.pump();
    expect((fresh.width, fresh.height), (45.0, 45.0));
    expect(fresh.hasSize, isTrue);
  });

  test('every server name of a photo place starts the same Live Preview turn', () {
    expect(viewForAngleLabel('Front View'), GsbPhotoView.front);
    expect(viewForAngleLabel('Full Shop Front View'), GsbPhotoView.front);
    expect(viewForAngleLabel('Left View'), GsbPhotoView.left);
    expect(viewForAngleLabel('Left Side View'), GsbPhotoView.left);
    expect(viewForAngleLabel('Right View'), GsbPhotoView.right);
    expect(viewForAngleLabel('Right Side View'), GsbPhotoView.right);
    expect(viewForAngleLabel('Long Shot'), isNull);
  });
}
