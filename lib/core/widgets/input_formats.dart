import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// What a person may type into a field. Anything else is dropped as they type or paste, so a letter never
/// appears in a phone number and a number never runs past its length. The backend checks the same rules again.

/// Mobile number: digits only, at most 10 (the fixed +91 is drawn by [PhonePrefix], never typed or stored).
final List<TextInputFormatter> phoneFormat = [
  FilteringTextInputFormatter.digitsOnly,
  LengthLimitingTextInputFormatter(10),
];

/// The 10 national digits of whatever was typed or pasted: spaces, "+91", a leading 0 or any other symbol are dropped.
String digitsOnlyPhone(String text) => text.replaceAll(RegExp(r'\D'), '');

/// Shows a mobile number as two groups of five ("98754 98745"). The space is display only and never counts toward the
/// 10-digit limit; use [digitsOnlyPhone] to read the value. A pasted "+91 ..." / "91..." / "0..." keeps only the 10 digits.
class PhoneGroupFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    var digits = digitsOnlyPhone(newValue.text);
    final oldDigits = digitsOnlyPhone(oldValue.text);
    var cursorDigits = digitsOnlyPhone(newValue.text.substring(0, newValue.selection.baseOffset.clamp(0, newValue.text.length))).length;

    if (digits.length > oldDigits.length + 1) {
      // A paste (more than one digit arrived at once): drop a country code / trunk prefix.
      var cut = 0;
      if (digits.length == 12 && digits.startsWith('91')) cut = 2;
      if (digits.length == 11 && digits.startsWith('0')) cut = 1;
      if (cut > 0) {
        digits = digits.substring(cut);
        cursorDigits = (cursorDigits - cut).clamp(0, digits.length);
      }
    } else if (digits == oldDigits && newValue.text.length < oldValue.text.length && oldDigits.length > 5) {
      // Backspace landed on the display space: remove the digit before it instead of doing nothing.
      final at = oldValue.text.indexOf(' ');
      if (at > 0 && digits.length > at - 1) {
        digits = digits.substring(0, at - 1) + digits.substring(at);
        cursorDigits = at - 1;
      }
    }

    if (digits.length > 10) digits = digits.substring(0, 10);
    cursorDigits = cursorDigits.clamp(0, digits.length);
    final text = digits.length > 5 ? '${digits.substring(0, 5)} ${digits.substring(5)}' : digits;
    final offset = cursorDigits > 5 ? cursorDigits + 1 : cursorDigits;
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: offset.clamp(0, text.length)));
  }
}

/// Registration mobile box: digits only, grouped "98754 98745", at most 10 digits.
final List<TextInputFormatter> groupedPhoneFormat = [PhoneGroupFormatter()];

/// Whole number, optionally limited in length (a quantity, a code).
List<TextInputFormatter> digitsFormat([int? max]) => [
      FilteringTextInputFormatter.digitsOnly,
      if (max != null) LengthLimitingTextInputFormatter(max),
    ];

/// A size or an amount: digits and one dot, at most [places] decimals and [maxLength] characters.
List<TextInputFormatter> decimalFormat({int places = 2, int maxLength = 9}) => [
      FilteringTextInputFormatter.allow(RegExp('^\\d*\\.?\\d{0,$places}')),
      LengthLimitingTextInputFormatter(maxLength),
    ];

/// A code or key the administrator types (media code GSB_2D, installation code wall_mount, question key fascia_material): letters,
/// digits and `_` only, at most [max], changed to capitals ([upper]) or small letters as it is typed.
List<TextInputFormatter> codeFormat({required int max, bool upper = false}) => [
      FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9_]')),
      TextInputFormatter.withFunction((o, n) => n.copyWith(text: upper ? n.text.toUpperCase() : n.text.toLowerCase())),
      LengthLimitingTextInputFormatter(max),
    ];

/// Free text the administrator types (a name, a label, an option): no `<` or `>` and no control characters, at most [max].
List<TextInputFormatter> safeTextFormat(int max) => [
      FilteringTextInputFormatter.deny(RegExp(r'[<>\u0000-\u001f]')),
      LengthLimitingTextInputFormatter(max),
    ];

/// The country code shown inside every mobile number box (not typed, not part of the value).
const String phonePrefix = '+91 ';

/// A stored 10-digit mobile number shown with its country code: "+91 9876543210".
/// Blank stays blank, an existing +91 is not doubled.
String showMobile(String? raw) {
  var d = (raw ?? '').replaceAll(RegExp(r'\D'), '');
  if (d.length == 12 && d.startsWith('91')) {
    d = d.substring(2);
  } else if (d.length == 11 && d.startsWith('0')) {
    d = d.substring(1);
  }
  return d.isEmpty ? '' : '$phonePrefix$d';
}

/// The "+91" chip at the left edge of every mobile number box. Use as `prefixIcon: const PhonePrefix()`.
class PhonePrefix extends StatelessWidget {
  const PhonePrefix({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      // A fixed width: a Container with `alignment` grows to fill the whole prefix slot, which left the
      // typing area with no room (the number could not be entered).
      child: Container(
        width: 56,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.onSurface.withValues(alpha: 0.06),
          border: Border(right: BorderSide(color: scheme.outlineVariant)),
        ),
        child: Text('+91', style: TextStyle(fontWeight: FontWeight.w600, color: scheme.onSurfaceVariant)),
      ),
    );
  }
}

/// The longest text the server accepts in each place of a recce draft. The boxes stop at these lengths while typing, so a save is
/// never refused as a whole because one text was too long (the server checks the same limits again).
const int maxBoardNameLength = 80;
const int maxNoteLength = 500;
const int maxPlacementLength = 120;
const int maxTextAnswerLength = 300;

/// Stops typing and pasting at [max] characters (line breaks are allowed, for notes).
List<TextInputFormatter> lengthFormat(int max) => [LengthLimitingTextInputFormatter(max)];
