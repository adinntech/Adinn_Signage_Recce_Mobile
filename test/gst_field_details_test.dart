import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/utils/gst.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/board/gst_field.dart';
import 'package:signage_recce/state/app_controller.dart';

import 'package:signage_recce/data/storage/local_store.dart';

Future<void> _show(WidgetTester tester, Shop shop) async {
  final c = AppController(store: MemoryLocalStore());
  await tester.pumpWidget(
    ChangeNotifierProvider<AppController>.value(
      value: c,
      child: MaterialApp(home: Scaffold(body: GstField(shop: shop, enabled: true))),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('a valid number nobody knows still shows state, PAN and holder type', (tester) async {
    final shop = Shop(id: 's', projectId: 'p', taskId: 't', name: 'X', gstNumber: '33AFOPU0177R1ZL')
      ..gstCheck = const GstCheck(
        gstin: '33AFOPU0177R1ZL',
        state: 'UNAVAILABLE',
        stateName: 'Tamil Nadu (33)',
        pan: 'AFOPU0177R',
        entityType: 'Individual / proprietor',
      );
    await _show(tester, shop);
    expect(find.textContaining('Valid GST number', findRichText: true), findsOneWidget);
    expect(find.textContaining('Tamil Nadu (33)', findRichText: true), findsOneWidget);
    expect(find.textContaining('PAN AFOPU0177R · Individual / proprietor', findRichText: true), findsOneWidget);
  });

  testWidgets('a wrong check character shows the whole error, not a cut line', (tester) async {
    final shop = Shop(id: 's', projectId: 'p', taskId: 't', name: 'X');
    await _show(tester, shop);
    await tester.enterText(find.byKey(const Key('gst_field')), '33AAACA2094M1ZK');
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byKey(const Key('gst_field'))).decoration!.errorMaxLines,
      3,
    );
    expect(find.textContaining('check character does not match', findRichText: true), findsOneWidget);
  });
}
