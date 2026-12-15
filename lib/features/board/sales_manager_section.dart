import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../features/live_recce/data/live_services.dart';
import '../../features/live_recce/data/sales_manager_controller.dart';
import '../../l10n/l10n.dart';
import '../../data/services/location_service.dart';
import '../photos/gps_camera.dart';

/// Takes the visiting card picture with the camera only (2026-12-08: no gallery), the rear lens preferred; the system camera screen has
/// its own Retake / OK. null = cancelled. The section always passes [ImageSource.camera].
typedef CardPicker = Future<XFile?> Function(ImageSource source);

Future<XFile?> pickCardImage(ImageSource source) =>
    ImagePicker().pickImage(source: ImageSource.camera, preferredCameraDevice: CameraDevice.rear, maxWidth: 1600, maxHeight: 1600, imageQuality: 85);

/// The phone number field accepts ASCII digits 0-9 only, at most ten (2026-12-08). A typed or pasted / autofilled value with anything
/// else (+91, spaces, dashes, letters, other digit scripts) is refused as a whole, never cut or rewritten; deleting is always allowed so
/// an older stored value (eg "+91 ...") can be corrected.
class SalesPhoneFormatter extends TextInputFormatter {
  SalesPhoneFormatter({this.onRefused});

  final VoidCallback? onRefused;
  static final _ok = RegExp(r'^[0-9]{0,10}$');

  static bool _isDeletion(String old, String now) {
    if (now.length >= old.length) return false;
    var p = 0;
    while (p < now.length && old.codeUnitAt(p) == now.codeUnitAt(p)) {
      p++;
    }
    return old.substring(p + old.length - now.length) == now.substring(p);
  }

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (_ok.hasMatch(newValue.text) || _isDeletion(oldValue.text, newValue.text)) return newValue;
    onRefused?.call();
    return oldValue;
  }
}

/// The server accepts a picture up to 3 MB; checked here first so the person gets a clear message instead of a failed upload.
const salesCardMaxBytes = 3 * 1024 * 1024;

/// "Sales Manager Details" section of the board editor: four OPTIONAL, independent parts (name, email, phone, visiting card photo) kept
/// once per shop of the project. Every media line and board of the shop shows the same record. Nothing here is a readiness item.
class SalesManagerSection extends StatefulWidget {
  const SalesManagerSection({super.key, required this.shopId, required this.enabled, this.picker, this.locationService});

  final String shopId;
  final bool enabled;

  /// Test / override hook. null (production) = the in-app rear-first camera (`captureSitePhoto`), because the system camera app
  /// behind `image_picker` ignores the rear hint on many phones and reopens the front lens.
  final CardPicker? picker;

  /// Test hook for the phone's location. With a [picker] hook and no [locationService] the legacy test path skips GPS (the old tests
  /// never had a location); production (both null) always reads a fresh fix at the shutter and refuses the card without one.
  final LocationService? locationService;

  @override
  State<SalesManagerSection> createState() => _SalesManagerSectionState();
}

class _SalesManagerSectionState extends State<SalesManagerSection> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _phone = TextEditingController();
  final _nameFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _phoneFocus = FocusNode();
  SalesManagerController? _c;
  String? _emailErr;
  String? _phoneErr;
  String? _pickErr;
  bool _phoneRefused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(SalesManagerSection old) {
    super.didUpdateWidget(old);
    if (old.shopId != widget.shopId) _bind();
  }

  void _bind() {
    SalesManagerController? next;
    try {
      next = context.read<LiveServices>().salesManagers.of(widget.shopId);
    } catch (_) {
      next = null; // not a live (signed-in) run: there is no server to keep it
    }
    if (identical(next, _c)) return;
    _c?.flush();
    _c?.removeListener(_fill);
    _c = next;
    _emailErr = _phoneErr = _pickErr = null;
    _name.clear();
    _email.clear();
    _phone.clear();
    final c = _c;
    if (c == null) return;
    c.addListener(_fill);
    _fill();
    if (!c.loaded) c.load();
  }

  /// Shows the shop's values; a field the person is typing in is never rewritten.
  void _fill() {
    final c = _c;
    if (c == null) return;
    void put(TextEditingController t, FocusNode f, String field) {
      final v = c.valueOf(field);
      if (!f.hasFocus && t.text != v) t.text = v;
    }

    put(_name, _nameFocus, 'name');
    put(_email, _emailFocus, 'email');
    put(_phone, _phoneFocus, 'phone');
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _c?.flush();
    _c?.removeListener(_fill);
    for (final x in [_name, _email, _phone]) {
      x.dispose();
    }
    for (final f in [_nameFocus, _emailFocus, _phoneFocus]) {
      f.dispose();
    }
    super.dispose();
  }

  void _changed(String field, String v) {
    final c = _c;
    if (c == null) return;
    setState(() {
      if (field == 'email') _emailErr = SalesManagerController.emailError(v);
      if (field == 'phone') {
        _phoneErr = SalesManagerController.phoneError(v);
        _phoneRefused = false;
      }
    });
    // Only an empty or valid value is stored; an invalid one stays in the field and the saved value is untouched.
    if (field == 'email' && _emailErr != null) return;
    if (field == 'phone' && _phoneErr != null) return;
    c.edit(field, v);
  }

  /// Camera only (never the gallery, not even as a fallback). A cancel, a refused permission, a missing / broken camera or an unreadable
  /// picture changes nothing: the saved card stays until a new one is stored (the controller keeps it when the upload fails).
  Future<void> _pick() async {
    final c = _c;
    if (c == null) return;
    setState(() => _pickErr = null);
    final XFile? x;
    final Uint8List bytes;
    try {
      final custom = widget.picker;
      if (custom != null && widget.locationService == null) {
        x = await custom(ImageSource.camera);
      } else {
        // 2026-12-15: a visiting-card photo is a camera capture, so it carries its own fresh GPS read at the shutter. No fix (denied /
        // off / timeout) = no card (the saved one stays); the person sees why with Retry / Open settings. The fix is not sent: the
        // card endpoint has no place for it (it is a supporting document, not site evidence).
        final shot = await captureCameraWithGps(context, maxWidth: 1600, preview: false, service: widget.locationService, shooter: custom == null ? null : (ctx, g) => custom(ImageSource.camera));
        x = shot?.file;
      }
      if (x == null || !mounted) return; // cancelled or no location: the saved card stays
      bytes = await x.readAsBytes();
    } on PlatformException catch (e) {
      if (!mounted) return;
      final denied = e.code.contains('denied') || e.code.contains('permission');
      setState(() => _pickErr = denied ? 'Camera permission is needed. Allow it in Settings and try again.' : 'The camera could not be opened. Try again.');
      return;
    } catch (_) {
      if (mounted) setState(() => _pickErr = 'The camera could not be opened. Try again.');
      return;
    }
    if (!mounted) return;
    if (bytes.length > salesCardMaxBytes) {
      setState(() => _pickErr = 'The picture is larger than 3 MB. Take it again.');
      return;
    }
    final name = x.name.toLowerCase();
    await c.setCard(bytes, filename: name.endsWith('.png') ? 'card.png' : 'card.jpg');
  }

  Future<void> _confirmRemove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.ui('Remove Photo')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
          FilledButton(key: const Key('sm_card_remove_ok'), onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.ui('Remove Photo'))),
        ],
      ),
    );
    if (ok == true) await _c?.removeCard();
  }

  void _preview(Uint8List bytes) => showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: SizedBox(
            width: double.infinity,
            height: MediaQuery.sizeOf(ctx).height * 0.7,
            child: Stack(children: [
              Positioned.fill(child: InteractiveViewer(child: Image.memory(bytes, key: const Key('sm_card_full'), fit: BoxFit.contain))),
              Positioned(right: 0, top: 0, child: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx))),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final live = c != null;
    final enabled = widget.enabled && live;
    InputDecoration deco(String label, String hint, {String? error}) => InputDecoration(labelText: context.ui(label), hintText: context.ui(hint), isDense: true, errorText: error == null ? null : context.ui(error));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!live) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(context.ui('Sales manager details are saved for live shops after sign-in.'), style: const TextStyle(fontSize: 12))),
        // The floating label of an outlined field is drawn above the field's own box and the editor's Stepper clips its step content:
        // without this gap the label of the FIRST field ("Sales Person Name") was cut off.
        const SizedBox(height: 12),
        TextField(
          key: const Key('sm_name'),
          controller: _name,
          focusNode: _nameFocus,
          enabled: enabled,
          maxLength: 120,
          textCapitalization: TextCapitalization.words,
          inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[<>]'))],
          decoration: deco('Sales Person Name', 'Enter sales person name').copyWith(counterText: ''),
          onChanged: (v) => _changed('name', v),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('sm_email'),
          controller: _email,
          focusNode: _emailFocus,
          enabled: enabled,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          inputFormatters: [LengthLimitingTextInputFormatter(254), FilteringTextInputFormatter.deny(RegExp(r'\s'))],
          decoration: deco('Email', 'Enter email address', error: _emailErr),
          onChanged: (v) => _changed('email', v),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('sm_phone'),
          controller: _phone,
          focusNode: _phoneFocus,
          enabled: enabled,
          keyboardType: TextInputType.phone,
          autofillHints: const [AutofillHints.telephoneNumberNational],
          inputFormatters: [SalesPhoneFormatter(onRefused: () => setState(() => _phoneRefused = true))],
          decoration: deco('Phone Number', 'Enter phone number', error: _phoneRefused ? 'Only digits 0-9 are allowed (no +91, spaces or symbols)' : _phoneErr),
          onChanged: (v) => _changed('phone', v),
        ),
        const SizedBox(height: 14),
        Text(context.ui('Visiting Card Photo'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 6),
        if (c != null) _card(context, c, enabled),
        if (c != null) _status(context, c),
      ],
    );
  }

  Widget _card(BuildContext context, SalesManagerController c, bool enabled) {
    final bytes = c.cardBytes;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          key: const Key('sm_card_thumb'),
          onTap: bytes == null ? null : () => _preview(bytes),
          child: Container(
            width: 84,
            height: 64,
            decoration: BoxDecoration(border: Border.all(color: Colors.black12), borderRadius: BorderRadius.circular(8), color: Colors.white),
            clipBehavior: Clip.antiAlias,
            child: c.cardBusy
                ? const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)))
                : bytes != null
                    ? Image.memory(bytes, fit: BoxFit.cover)
                    : Icon(c.saved.hasCard ? Icons.credit_card : Icons.add_a_photo_outlined, color: Colors.black38),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Wrap(spacing: 8, runSpacing: 4, children: [
            OutlinedButton.icon(
              key: const Key('sm_card_add'),
              onPressed: enabled && !c.cardBusy ? _pick : null,
              icon: const Icon(Icons.photo_camera_outlined, size: 18),
              label: Text(context.ui(c.saved.hasCard ? 'Replace Photo' : 'Add Visiting Card Photo')),
            ),
            if (c.saved.hasCard)
              TextButton.icon(
                key: const Key('sm_card_remove'),
                onPressed: enabled && !c.cardBusy ? _confirmRemove : null,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text(context.ui('Remove Photo')),
              ),
          ]),
        ),
      ],
    );
  }

  Widget _status(BuildContext context, SalesManagerController c) {
    Widget line(String text, {Color? color, VoidCallback? retry, Key? key}) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Expanded(child: Text(context.ui(text), key: key, style: TextStyle(fontSize: 12, color: color ?? Colors.black54))),
            if (retry != null) TextButton(onPressed: retry, child: Text(context.ui('Retry'))),
          ]),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_pickErr != null) line(_pickErr!, color: AdinnColors.warning, key: const Key('sm_pick_error')),
      if (c.cardError != null) line('Could not save the visiting card. The earlier card is unchanged.', color: AdinnColors.warning, retry: c.retryCard, key: const Key('sm_card_error')),
      if (c.saveError != null) line('Not saved yet. Tap Retry.', color: AdinnColors.warning, retry: c.flush, key: const Key('sm_save_error')),
      if (c.loadError != null && !c.loaded) line('Not saved yet. Tap Retry.', color: AdinnColors.warning, retry: c.load),
      line('Saved on the server for this shop only.'),
    ]);
  }
}

/// The neutral one-line summary under the section heading (never an error: the whole section is optional).
String salesManagerSummary(SalesManagerController? c) => c != null && c.hasAny ? 'Sales Manager Details saved' : 'Optional · No details entered';
