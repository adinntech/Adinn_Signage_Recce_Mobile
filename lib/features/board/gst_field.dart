import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/utils/gst.dart';
import '../../data/models/models.dart';
import '../../features/live_recce/data/live_services.dart';
import '../../l10n/l10n.dart';
import '../../state/app_controller.dart';

/// Optional shop-level GST number. One value for the whole shop: every media
/// group shows (and edits) the same field. Empty never blocks completion; a
/// non-empty value is only format-checked.
class GstField extends StatefulWidget {
  const GstField({super.key, required this.shop, required this.enabled});

  final Shop shop;
  final bool enabled;

  @override
  State<GstField> createState() => _GstFieldState();
}

class _GstFieldState extends State<GstField> {
  late final TextEditingController _c = TextEditingController(
    text: widget.shop.gstNumber,
  );
  String? _error;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  bool _checking = false;

  void _changed(String v) {
    final err = Gst.error(v);
    setState(() => _error = err);
    // Only a valid (or empty) value is stored; an invalid draft stays in the
    // field without overwriting the saved number.
    if (err == null) {
      context.read<AppController>().setShopGst(widget.shop, v);
      if (Gst.normalize(v).isNotEmpty) _verify();
    }
  }

  /// Asks the server (GST portal) once per stored number. Offline / no
  /// lookup / any failure = "could not be verified"; the recce never blocks.
  Future<void> _verify() async {
    final number = widget.shop.gstNumber;
    if (number.isEmpty || widget.shop.gstCheck?.gstin == number) return;
    final app = context.read<AppController>();
    LiveServices? services;
    try {
      services = context.read<LiveServices>();
    } catch (_) {
      return; // not a live (logged-in) run: nothing to ask
    }
    setState(() => _checking = true);
    GstCheck result;
    try {
      result = await services.api.checkGst(number);
    } catch (_) {
      result = GstCheck(gstin: number, state: 'UNAVAILABLE', checkedAt: DateTime.now());
    }
    if (!mounted) return;
    app.setShopGstCheck(widget.shop, result);
    setState(() => _checking = false);
  }

  String? _verdict(BuildContext context) {
    final c = widget.shop.gstCheck;
    if (_checking) return context.ui('Checking GST number…');
    if (c == null || c.gstin != widget.shop.gstNumber) return null;
    return switch (c.state) {
      'VERIFIED' => '✔ ${c.legalName.isNotEmpty ? c.legalName : context.ui('Verified on GST portal')}',
      'INACTIVE' => '⚠ ${context.ui('GST status')}: ${c.status}',
      'NOT_FOUND' => '⚠ ${context.ui('Not found on GST portal')}',
      _ => context.ui('Could not be verified (format check only)'),
    };
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextField(
      key: const Key('gst_field'),
      controller: _c,
      enabled: widget.enabled,
      textCapitalization: TextCapitalization.characters,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9 ]')),
        LengthLimitingTextInputFormatter(20),
      ],
      decoration: InputDecoration(
        labelText: context.t.gstLabel,
        helperText: _verdict(context) ?? context.ui('Shop-level. Checked with the GST portal when online.'),
        isDense: true,
        errorText: _error,
      ),
      onChanged: _changed,
    ),
  );
}
