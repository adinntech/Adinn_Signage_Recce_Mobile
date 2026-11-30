import 'package:flutter/material.dart';

import '../../data/models/installation_poles.dart';
import '../../l10n/l10n.dart';

/// Compact READ-ONLY summary of the automatic ground-pole arrangement of ONE
/// physical board (Single / Double Pole only). All values come from the single
/// [InstallationPoles] calculation; nothing here is a question or stored.
class InstallationPoleSummary extends StatelessWidget {
  const InstallationPoleSummary({super.key, required this.poles, this.unitKey});

  final InstallationPoles poles;
  final String? unitKey;

  static String ft(double v) {
    final s = v.toStringAsFixed(2);
    return '${s.replaceFirst(RegExp(r'\.?0+$'), '')} ft';
  }

  @override
  Widget build(BuildContext context) {
    if (!poles.applicable) return const SizedBox.shrink();
    final single = poles.mainPoles == 1;
    final rows = <(String, String)>[
      (context.ui('Pole length'), ft(poles.totalLengthFt)),
      (context.ui('Foundation depth'), ft(poles.embedmentFt)),
      (context.ui('Above-ground height'), ft(poles.aboveGroundFt)),
      (context.ui('Main poles'), '${poles.mainPoles}'),
      (context.ui('Additional poles'), '${poles.additionalPoles}'),
      (context.ui('Total poles'), '${poles.totalPoles}'),
      if (!single) ...[
        (context.ui('Edge offset (each side)'), ft(poles.edgeOffsetFt)),
        (
          context.ui('Centre-to-centre spacing'),
          poles.spacingFt > 0 ? ft(poles.spacingFt) : '—',
        ),
      ],
      (
        context.ui('Additional support poles required'),
        poles.supportPolesRequired ? context.ui('Yes') : context.ui('No'),
      ),
    ];
    return Container(
      key: Key('pole_summary_${unitKey ?? ''}'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (label, value) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(label, style: const TextStyle(fontSize: 12.5)),
                  ),
                  Text(
                    value,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          if (!poles.valid)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                context.ui(
                  'Check board size / mounting: the pole arrangement needs review.',
                ),
                style: const TextStyle(fontSize: 12, color: Colors.deepOrange),
              ),
            ),
        ],
      ),
    );
  }
}
