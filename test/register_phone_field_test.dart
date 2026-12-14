import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/widgets/input_formats.dart';

Future<TextEditingController> _pump(WidgetTester t, {double width = 360}) async {
  final c = TextEditingController();
  await t.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          child: TextField(
            controller: c,
            keyboardType: TextInputType.phone,
            inputFormatters: groupedPhoneFormat,
            decoration: const InputDecoration(labelText: 'Phone number *', prefixIcon: PhonePrefix()),
          ),
        ),
      ),
    ),
  ));
  return c;
}

void main() {
  testWidgets('root cause: the +91 chip must not swallow the typing area', (t) async {
    await _pump(t);
    // Before the fix the chip filled the whole prefix slot and the editable text area had ~0 width.
    expect(t.getSize(find.byType(EditableText)).width, greaterThan(150));
    expect(t.getSize(find.text('+91')).width, lessThan(60));
  });

  testWidgets('typing 9875498745 shows 98754 98745 and the field is editable with a phone keyboard', (t) async {
    final c = await _pump(t);
    await t.tap(find.byType(TextField));
    await t.pump();
    await t.enterText(find.byType(TextField), '9875498745');
    expect(c.text, '98754 98745');
    expect(digitsOnlyPhone(c.text), '9875498745');
    expect(t.widget<TextField>(find.byType(TextField)).keyboardType, TextInputType.phone);
  });

  testWidgets('more than 10 digits, letters and symbols are dropped', (t) async {
    final c = await _pump(t);
    await t.enterText(find.byType(TextField), '98754987451234');
    expect(c.text, '98754 98745');
    await t.enterText(find.byType(TextField), '98a7-5#4');
    expect(c.text, '98754');
    await t.enterText(find.byType(TextField), '987');
    expect(c.text, '987');
  });

  testWidgets('paste: spaces, +91 and 0 prefix are handled without doubling the code', (t) async {
    final c = await _pump(t);
    await t.enterText(find.byType(TextField), '98754 98745');
    expect(c.text, '98754 98745');
    await t.enterText(find.byType(TextField), '');
    await t.enterText(find.byType(TextField), '+91 98754 98745');
    expect(c.text, '98754 98745');
    await t.enterText(find.byType(TextField), '');
    await t.enterText(find.byType(TextField), '+919875498745');
    expect(c.text, '98754 98745');
    await t.enterText(find.byType(TextField), '');
    await t.enterText(find.byType(TextField), '09875498745');
    expect(c.text, '98754 98745');
  });

  test('formatter: backspace over the space removes the digit before it; middle edits keep the cursor', () {
    final f = PhoneGroupFormatter();
    const old = TextEditingValue(text: '98754 98745', selection: TextSelection.collapsed(offset: 6));
    // Backspace on the space (cursor right after it).
    var out = f.formatEditUpdate(old, const TextEditingValue(text: '9875498745', selection: TextSelection.collapsed(offset: 5)));
    expect(out.text, '98759 8745'); // 9875|98745 regrouped in fives
    expect(out.selection.baseOffset, 4);
    // Delete a digit after the space.
    out = f.formatEditUpdate(old, const TextEditingValue(text: '98754 8745', selection: TextSelection.collapsed(offset: 6)));
    expect(out.text, '98754 8745');
    expect(out.selection.baseOffset, 5); // right after the 5th digit
    // Insert a digit in the middle (before the space).
    out = f.formatEditUpdate(
        const TextEditingValue(text: '9875 98745', selection: TextSelection.collapsed(offset: 4)),
        const TextEditingValue(text: '98765 98745', selection: TextSelection.collapsed(offset: 3)));
    expect(out.text, '98765 98745');
    expect(out.selection.baseOffset, 3);
  });
}
