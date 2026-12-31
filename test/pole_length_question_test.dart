import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/board/site_questions_form.dart';

/// Pole length is a Site Question for single / double pole boards only (2026-12-31). Mocked data, no server.
void main() {
  SiteQuestion? pole(String media, String? inst) => SignageCatalog.questionsFor(media, inst).where((q) => q.id == 'pole_length').firstOrNull;

  test('single and double pole ask Pole length (ft, required, positive); other installations do not', () {
    for (final media in ['GSB', 'NLB', 'ACRYLIC']) {
      for (final inst in ['single_pole', 'double_pole']) {
        final q = pole(media, inst);
        if (SignageCatalog.questionsFor(media, inst).isEmpty) continue;
        expect(q, isNotNull, reason: '$media / $inst');
        expect((q!.unit, q.required, q.positive, q.type), ('ft', true, true, QuestionType.number));
      }
      for (final inst in ['wall_mount', 'shop_fascia', 'rooftop', null]) {
        expect(pole(media, inst), isNull, reason: '$media / $inst');
      }
    }
  });

  test('only a number above zero counts as an answer', () {
    final q = pole('NLB', 'double_pole')!;
    for (final v in [10, 10.5, 7.25, '12']) {
      expect(q.isAnswered({'pole_length': v}), isTrue, reason: '$v');
    }
    for (final v in [0, 0.0, -1, null, '', 'abc']) {
      expect(q.isAnswered({'pole_length': v}), isFalse, reason: '$v');
    }
  });

  test('it is installation-specific, so Copy Common Answers never carries it to another board', () {
    expect(SignageCatalog.isInstallationSpecific('double_pole', 'pole_length'), isTrue);
    expect(SignageCatalog.isInstallationSpecific('single_pole', 'pole_length'), isTrue);
  });

  testWidgets('field: numeric only (letters and minus never enter), decimal kept, zero shows an inline error', (tester) async {
    final q = pole('NLB', 'double_pole')!;
    final saved = <String, Object?>{};
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => SiteQuestionsForm(
            questions: [q],
            answers: Map.of(saved),
            onChanged: (id, v) => setState(() => saved[id] = v),
          ),
        ),
      ),
    ));
    final field = find.byKey(const Key('q_pole_length'));
    await tester.enterText(field, 'ab-c');
    await tester.pump();
    expect(saved['pole_length'], isNull);
    await tester.enterText(field, '10.5');
    await tester.pump();
    expect(saved['pole_length'], 10.5);
    expect(find.text('Pole length must be greater than zero.'), findsNothing);
    await tester.enterText(field, '0');
    await tester.pump();
    expect(find.text('Pole length must be greater than zero.'), findsOneWidget);
    expect(q.isAnswered(saved.cast<String, dynamic>()), isFalse);
  });
}
