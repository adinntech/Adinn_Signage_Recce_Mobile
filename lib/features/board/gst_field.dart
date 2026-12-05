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
  void initState() {
    super.initState();
    // A number typed earlier that the server never got (offline, or typed before it was kept on the server) is sent now.
    if (widget.enabled && widget.shop.gstNumber.isNotEmpty && widget.shop.gstCheck == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sync();
      });
    }
  }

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
      _sync();
    }
  }

  /// Saves the number on the server (it checks it again and asks the GST portal once), so it follows the shop to every device and
  /// stays after a logout or reinstall. Offline / no lookup / any failure = "could not be verified"; the recce never blocks.
  Future<void> _sync() async {
    final number = widget.shop.gstNumber;
    if (number.isNotEmpty && widget.shop.gstCheck?.gstin == number) return;
    final app = context.read<AppController>();
    LiveServices? services;
    try {
      services = context.read<LiveServices>();
    } catch (_) {
      return; // not a live (logged-in) run: nothing to ask
    }
    if (number.isNotEmpty) setState(() => _checking = true);
    GstCheck? result;
    try {
      result = (await services.api.saveGst(widget.shop.id, number)).gstCheck;
    } catch (_) {
      if (number.isNotEmpty) result = GstCheck(gstin: number, state: 'UNAVAILABLE', checkedAt: DateTime.now());
    }
    if (!mounted) return;
    if (result != null) app.setShopGstCheck(widget.shop, result);
    setState(() => _checking = false);
  }

  /// What else the server knows of the registration: PAN, type and address (only the lines that exist).
  List<String> _details(GstCheck c) => [
    if (c.pan.isNotEmpty) 'PAN ${c.pan}${c.entityType.isNotEmpty ? ' · ${c.entityType}' : ''}',
    if (c.address.isNotEmpty) c.address,
  ];

  String? _verdict(BuildContext context) {
    final c = widget.shop.gstCheck;
    if (_checking) return context.ui('Checking GST number…');
    if (c == null || c.gstin != widget.shop.gstNumber) {
      // Instant, offline answer while the portal has not been asked (or cannot be): the number is complete and its check
      // character is right.
      final n = Gst.normalize(_c.text);
      if (n.isNotEmpty && _error == null) return '✔ ${context.ui('Valid GST number')} · ${Gst.stateOf(n)}';
      return null;
    }
    return switch (c.state) {
      'VERIFIED' => [
        '✔ ${c.legalName.isNotEmpty ? c.legalName : context.ui('Verified on GST portal')}',
        ..._details(c),
      ].join('\n'),
      'INACTIVE' => ['⚠ ${context.ui('GST status')}: ${c.status}', if (c.legalName.isNotEmpty) c.legalName, ..._details(c)].join('\n'),
      'NOT_FOUND' => '⚠ ${context.ui('Not found on GST portal')}',
      // Portal could not be asked (or does not know it): show what the number itself says (state, PAN, holder type), as the server sent it.
      _ => [
        if (c.stateName.isNotEmpty) '✔ ${context.ui('Valid GST number')} · ${c.stateName}' else context.ui('Could not be verified (format check only)'),
        ..._details(c),
      ].join('\n'),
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
        // A GST number is exactly 15 letters / digits: nothing else can be typed or pasted, and nothing after the 15th character.
        FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
        LengthLimitingTextInputFormatter(15),
      ],
      decoration: InputDecoration(
        labelText: context.t.gstLabel,
        helperText: _verdict(context) ?? context.ui('Shop-level. Checked with the GST portal when online.'),
        helperMaxLines: 6,
        errorMaxLines: 3,
        isDense: true,
        errorText: _error == null ? null : context.ui(_error!),
      ),
      onChanged: _changed,
    ),
  );
}
