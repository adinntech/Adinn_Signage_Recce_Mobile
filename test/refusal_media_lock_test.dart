import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/presentation/shop_refusal_section.dart';

void main() {
  Widget host(ShopRefusalState? s) => MaterialApp(home: Scaffold(body: RefusalUnavailableNote(state: s)));

  testWidgets('media-added reason shows the note; other states show nothing', (t) async {
    await t.pumpWidget(host(const ShopRefusalState(canRefuse: false, blockedReason: 'MEDIA_ADDED')));
    expect(find.byKey(const Key('refusal_unavailable_note')), findsOneWidget);
    await t.pumpWidget(host(const ShopRefusalState(canRefuse: true)));
    expect(find.byKey(const Key('refusal_unavailable_note')), findsNothing);
    await t.pumpWidget(host(const ShopRefusalState(canRefuse: false, blockedReason: 'PROJECT_NOT_STARTED')));
    expect(find.byKey(const Key('refusal_unavailable_note')), findsNothing);
    await t.pumpWidget(host(null));
    expect(find.byKey(const Key('refusal_unavailable_note')), findsNothing);
  });
}
