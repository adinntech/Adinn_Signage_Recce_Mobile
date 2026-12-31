import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/input_formats.dart';
import '../../data/catalog/signage_catalog.dart';
import '../../data/models/models.dart';
import '../../l10n/l10n.dart';

/// Renders the dynamic site questions for the selected media + installation.
/// Questions with `showIf` rules appear/disappear as answers change.
class SiteQuestionsForm extends StatefulWidget {
  const SiteQuestionsForm({
    super.key,
    required this.questions,
    required this.answers,
    required this.onChanged,
    this.enabled = true,
    this.sectionOf,
    this.autoFilled = const {},
  });

  /// Optional section title per question (headers are shown when the
  /// section changes). Null = flat list exactly as before.
  final String Function(SiteQuestion q)? sectionOf;

  /// Question ids whose current value was auto-filled from another board.
  final Set<String> autoFilled;

  final List<SiteQuestion> questions;
  final Map<String, dynamic> answers;
  final void Function(String id, Object? value) onChanged;
  final bool enabled;

  @override
  State<SiteQuestionsForm> createState() => _SiteQuestionsFormState();
}

class _SiteQuestionsFormState extends State<SiteQuestionsForm> {
  final _ctrls = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final c in _ctrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrl(SiteQuestion q) {
    return _ctrls.putIfAbsent(q.id, () {
      final v = widget.answers[q.id];
      final text = v == null
          ? ''
          : v is num
          ? fmtNum(v.toDouble())
          : '$v';
      return TextEditingController(text: text);
    });
  }

  Widget _label(SiteQuestion q, bool missing) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text.rich(
            TextSpan(
              text: context.tq(q.label),
              children: [
                if (q.required)
                  const TextSpan(
                    text: ' *',
                    style: TextStyle(color: AdinnColors.red),
                  ),
              ],
            ),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
        ),
        if (widget.autoFilled.contains(q.id))
          Container(
            key: Key('autofilled_${q.id}'),
            margin: const EdgeInsets.only(left: 6),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: AdinnColors.success.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(context.ui('Auto-filled'),
              style: TextStyle(fontSize: 10.5, color: AdinnColors.success),
            ),
          ),
        if (missing)
          const Padding(
            padding: EdgeInsets.only(left: 6),
            child: Icon(
              Icons.error_outline,
              size: 16,
              color: AdinnColors.warning,
            ),
          ),
      ],
    );
  }

  Widget _input(SiteQuestion q) {
    final value = widget.answers[q.id];
    switch (q.type) {
      case QuestionType.yesNo:
        return Wrap(
          spacing: 8,
          children: [
            for (final opt in const [true, false])
              ChoiceChip(
                key: Key('q_${q.id}_$opt'),
                label: Text(opt ? context.t.yes : context.t.no),
                selected: value == opt,
                onSelected: widget.enabled
                    ? (_) => widget.onChanged(q.id, opt)
                    : null,
              ),
          ],
        );
      case QuestionType.choice:
        return Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final opt in q.options)
              ChoiceChip(
                key: Key('q_${q.id}_$opt'),
                label: Text(context.tq(opt)),
                selected: value == opt,
                onSelected: widget.enabled
                    ? (_) => widget.onChanged(q.id, opt)
                    : null,
              ),
          ],
        );
      case QuestionType.number:
        return TextField(
          key: Key('q_${q.id}'),
          controller: _ctrl(q),
          enabled: widget.enabled,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
          ],
          decoration: InputDecoration(
            isDense: true,
            hintText: q.hint != null ? context.ui(q.hint!) : (context.isTamil ? 'மதிப்பை உள்ளிடவும்' : 'Enter value'),
            suffixText: q.unit,
            // A positive-only number (pole length): 0 is refused inline (letters / minus never get in through the formatter).
            errorText: q.positive && _ctrl(q).text.trim().isNotEmpty && !((double.tryParse(_ctrl(q).text.trim()) ?? 0) > 0)
                ? context.ui('Pole length must be greater than zero.')
                : null,
          ),
          onChanged: (t) => widget.onChanged(q.id, double.tryParse(t)),
        );
      case QuestionType.text:
        return TextField(
          key: Key('q_${q.id}'),
          controller: _ctrl(q),
          enabled: widget.enabled,
          inputFormatters: lengthFormat(maxTextAnswerLength),
          decoration: InputDecoration(isDense: true, hintText: q.hint),
          onChanged: (t) => widget.onChanged(q.id, t.trim().isEmpty ? null : t),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.questions
        .where((q) => q.isVisible(widget.answers))
        .toList();
    if (visible.isEmpty) {
      return Text(context.ui('Select media and installation type to load site questions.'),
        style: TextStyle(color: AdinnColors.muted),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < visible.length; i++) ...[
          if (widget.sectionOf != null &&
              (i == 0 ||
                  widget.sectionOf!(visible[i]) !=
                      widget.sectionOf!(visible[i - 1])))
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 6, bottom: 10),
              child: Text(
                context.tSection(widget.sectionOf!(visible[i])),
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                  color: AdinnColors.red,
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _label(
                  visible[i],
                  visible[i].required &&
                      !visible[i].isAnswered(widget.answers),
                ),
                const SizedBox(height: 6),
                _input(visible[i]),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
