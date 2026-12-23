import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../../live_auth/domain/auth_models.dart' show LiveRole;
import '../../live_auth/presentation/live_auth_controller.dart';
import '../data/project_lifecycle_controller.dart';
import '../data/recce_models.dart' show formatInr;
import '../data/travel_controller.dart';
import '../data/travel_models.dart';
import 'capture_flow.dart';

/// Test hook: replaces the real camera + GPS capture ([captureGeoPhoto]) of the odometer screens.
typedef OdometerCapture = Future<CapturedPhoto?> Function(BuildContext context, {required String label});
OdometerCapture? odometerCaptureOverride;

/// Bike travel belongs to the in-house login (RECCE_EXECUTIVE) only; a vendor never sees any of it.
bool isInHouseTravelUser(BuildContext context) => context.read<LiveAuthController?>()?.user?.role == LiveRole.recceExecutive && context.read<TravelController?>() != null;

String fmtKm(double v) {
  if (v == v.roundToDouble()) return v.toInt().toString();
  final t = v.toStringAsFixed(2);
  return t.endsWith('0') ? t.substring(0, t.length - 1) : t;
}

String _money(double rupees) => formatInr((rupees * 100).round()) ?? '-';

String _when(DateTime t) {
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(l.day)}/${two(l.month)}/${l.year} ${two(l.hour)}:${two(l.minute)}';
}

String travelModeLabel(String mode) => switch (mode) {
      TravelMode.withBike => 'With Bike',
      TravelMode.publicTransport => 'Public Transport',
      TravelMode.both => 'Both (Bike + Public Transport)',
      // older sessions: the previous Without Bike choice is shown as public transport (the bike was not used at Start)
      TravelMode.withoutBike => 'Public Transport',
      TravelMode.bike => 'Bike',
      _ => mode,
    };

/* ---------------------------------------------------------------- mode dialog */

/// What the person chose at Start: the server travel mode and whether the Start carries the odometer (on the bike now).
typedef TravelStartChoice = ({String mode, bool odometer});

/// With Bike / Public Transport / Both. Both asks how the person starts (bike or public transport). Null = cancelled at any step:
/// nothing is started, no GPS is read, no bike journey is created.
Future<TravelStartChoice?> showTravelModeDialog(BuildContext context) async {
  final mode = await _travelSheet(context);
  if (mode == null) return null;
  if (mode == TravelMode.withBike) return (mode: mode, odometer: true);
  if (mode == TravelMode.publicTransport) return (mode: mode, odometer: false);
  if (!context.mounted) return null;
  final first = await _pickDialog(context, 'How are you starting now?', 'travel-both-cancel', const [
    ('travel-both-bike', Icons.two_wheeler, 'On the bike', 'Capture odometer and GPS.'),
    ('travel-both-transport', Icons.directions_bus, 'By public transport', 'Start a bike journey later from the Bike Travel card.'),
  ]);
  if (first == null) return null;
  return (mode: TravelMode.both, odometer: first == 'travel-both-bike');
}

/// Bottom-attached travel mode sheet: one radio card per mode, Continue stays disabled until one is chosen. Cancel, the Android Back
/// button and a tap on the dimmed background all return null (nothing is started).
Future<String?> _travelSheet(BuildContext context) => showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => const _TravelSheet(),
    );

class _TravelSheet extends StatefulWidget {
  const _TravelSheet();
  @override
  State<_TravelSheet> createState() => _TravelSheetState();
}

class _TravelSheetState extends State<_TravelSheet> {
  String? _selected;
  var _confirmed = false;

  static const _options = <(String, IconData, String, String)>[
    (TravelMode.withBike, Icons.two_wheeler, 'With Bike', 'Capture odometer and GPS.'),
    (TravelMode.publicTransport, Icons.directions_bus, 'Public Transport', 'Bus, train or other. No odometer.'),
    (TravelMode.both, Icons.commute, 'Both', 'Bike + Public Transport. Record each bike journey.'),
  ];

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(2)))),
          const SizedBox(height: 16),
          Text(context.ui('How are you travelling?'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(context.ui('Select your mode of travel for this recce.'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 13.5, color: Colors.black54)),
          const SizedBox(height: 14),
          for (final o in _options)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Semantics(
                inMutuallyExclusiveGroup: true,
                selected: _selected == o.$1,
                button: true,
                label: context.ui(o.$3),
                child: Material(
                  color: _selected == o.$1 ? primary.withValues(alpha: 0.06) : Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: _selected == o.$1 ? primary : Colors.black12, width: _selected == o.$1 ? 1.6 : 1)),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: ValueKey('travel-mode-${o.$1}'),
                    onTap: () => setState(() => _selected = o.$1),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                      child: Row(children: [
                        Container(width: 44, height: 44, decoration: BoxDecoration(color: primary.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)), child: Icon(o.$2, color: primary, size: 24)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                            Text(context.ui(o.$3), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5)),
                            const SizedBox(height: 2),
                            Text(context.ui(o.$4), style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
                          ]),
                        ),
                        const SizedBox(width: 8),
                        _selected == o.$1 ? Icon(Icons.check_circle, color: primary, size: 26) : const Icon(Icons.radio_button_unchecked, color: Colors.black38, size: 26),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('travel-mode-cancel'),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50), foregroundColor: Colors.black87),
                onPressed: () => Navigator.pop(context),
                child: Text(context.ui('Cancel')),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton.icon(
                key: const ValueKey('travel-mode-continue'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                // One pop only: a fast second tap must never close the screen under the sheet.
                onPressed: _selected == null || _confirmed
                    ? null
                    : () {
                        if (_confirmed) return;
                        setState(() => _confirmed = true);
                        Navigator.pop(context, _selected);
                      },
                label: Text(context.ui('Continue')),
                icon: const Icon(Icons.arrow_forward),
                iconAlignment: IconAlignment.end,
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

/// One compact choice dialog. Option keys: `travel-mode-` + value for travel modes, the value itself for the Both follow-up.
Future<String?> _pickDialog(BuildContext context, String title, String cancelKey, List<(String, IconData, String, String)> options) => showDialog<String>(
      context: context,
      builder: (ctx) {
        final primary = Theme.of(ctx).colorScheme.primary;
        Widget option(String mode, IconData icon, String label, String subtitle) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: primary.withValues(alpha: 0.55))),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey(mode.startsWith('travel-') ? mode : 'travel-mode-$mode'),
                  onTap: () => Navigator.pop(ctx, mode),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    child: Row(children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(color: primary.withValues(alpha: 0.1), shape: BoxShape.circle),
                        child: Icon(icon, color: primary, size: 24),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                          Text(ctx.ui(label), style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: primary)),
                          const SizedBox(height: 2),
                          Text(ctx.ui(subtitle), style: const TextStyle(fontSize: 12.5, color: Colors.black54)),
                        ]),
                      ),
                      Icon(Icons.chevron_right, color: primary),
                    ]),
                  ),
                ),
              ),
            );
        return Dialog(
          backgroundColor: Colors.white,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(18, 20, 18, 8),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(ctx.ui(title), textAlign: TextAlign.center, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                const SizedBox(height: 16),
                for (final o in options) option(o.$1, o.$2, o.$3, o.$4),
                Align(
                  alignment: Alignment.center,
                  child: TextButton(key: ValueKey(cancelKey), onPressed: () => Navigator.pop(ctx), child: Text(ctx.ui('Cancel'))),
                ),
              ]),
            ),
          ),
        );
      },
    );

/// Complete & End confirmation. For a bike-capable record the person also says whether return bike travel is still pending.
Future<({bool ok, bool returnPending})> showCompleteEndDialog(BuildContext context, {required String body, required bool bikeCapable}) async {
  var pending = false;
  final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, set) => AlertDialog(
            title: Text(ctx.ui('Complete & End')),
            scrollable: true,
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(body),
              if (bikeCapable)
                CheckboxListTile(
                  key: const ValueKey('return-pending-check'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: pending,
                  onChanged: (v) => set(() => pending = v == true),
                  title: Text(ctx.ui('Return bike travel pending?')),
                ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
              FilledButton(key: const ValueKey('complete-end-confirm'), onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.ui('Complete & End'))),
            ],
          ),
        ),
      ) ??
      false;
  return (ok: ok, returnPending: pending);
}

/* ---------------------------------------------------------------- odometer screen */

/// Camera-only odometer photo + typed reading. The submit button stays disabled until the photo, a valid reading and a fresh GPS fix
/// exist. [onSubmit] returns null on success, or the message to show (the evidence stays on the screen for a retry).
/// With [startKm] + [ratePerKm] the provisional comparison (distance, allowance) is shown; the server amount is the one that counts.
class TravelOdometerScreen extends StatefulWidget {
  const TravelOdometerScreen({
    super.key,
    required this.title,
    required this.submitLabel,
    required this.slot,
    required this.controller,
    required this.projectId,
    required this.onSubmit,
    this.startKm,
    this.startPhotoId,
    this.ratePerKm,
    this.intro,
    this.capture,
  });

  final String title, submitLabel, slot, projectId;
  final TravelController controller;
  final Future<String?> Function(OdometerEvidence evidence) onSubmit;
  final double? startKm, ratePerKm;
  final String? startPhotoId, intro;
  final OdometerCapture? capture;

  @override
  State<TravelOdometerScreen> createState() => _TravelOdometerScreenState();
}

class _TravelOdometerScreenState extends State<TravelOdometerScreen> {
  late TravelDraft _d = widget.controller.draft(widget.slot);
  late final _km = TextEditingController(text: _d.kmText);
  var _busy = false;
  String? _error;

  @override
  void dispose() {
    _km.dispose();
    super.dispose();
  }

  void _keep() => widget.controller.saveDraft(widget.slot, _d);

  Future<void> _capture() async {
    final cap = widget.capture ?? odometerCaptureOverride ?? (BuildContext c, {required String label}) => captureGeoPhoto(c, label: label);
    final p = await cap(context, label: context.ui('Odometer'));
    if (p == null || !mounted) return;
    setState(() {
      _d = TravelDraft(path: p.path, lat: p.lat, lng: p.lng, accuracy: p.accuracy, capturedAt: p.capturedAt, gpsAt: p.gpsAt, kmText: _km.text);
      _error = null;
    });
    _keep();
  }

  String? _kmProblem() {
    final t = _km.text.trim();
    if (t.isEmpty) return null;
    final k = parseOdometerKm(t);
    if (k == null) return 'Enter a valid reading: numbers only, up to 2 decimals.';
    final s = widget.startKm;
    if (s != null && k < s) return 'The end reading cannot be lower than the start reading.';
    return null;
  }

  Future<void> _submit() async {
    final ev = _d.evidence();
    if (ev == null || _busy) {
      setState(() => _error = 'The GPS reading is too old. Take the photo again.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await widget.onSubmit(ev);
    if (!mounted) return;
    if (err == null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  Widget _kv(String k, String v, {Key? key}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 5, child: Text(context.ui(k), style: const TextStyle(color: AdinnColors.muted))),
          Expanded(flex: 4, child: Text(v, key: key, textAlign: TextAlign.end, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
      );

  Widget _startPhoto() {
    final id = widget.startPhotoId;
    if (id == null) return const SizedBox.shrink();
    return FutureBuilder<Uint8List?>(
      future: widget.controller.photoBytes(widget.projectId, id),
      builder: (_, snap) => snap.data == null ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(bottom: 8), child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(snap.data!, height: 120, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox.shrink()))),
    );
  }

  Widget _comparison() {
    final s = widget.startKm, rate = widget.ratePerKm;
    if (s == null || rate == null) return const SizedBox.shrink();
    final e = parseOdometerKm(_km.text);
    final pv = e == null ? null : TravelPreview(startKm: s, endKm: e, ratePerKm: rate);
    final ok = pv != null && !pv.blocked;
    return Card(
      key: const ValueKey('travel-comparison'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _startPhoto(),
          _kv('Start KM', '${fmtKm(s)} km'),
          _kv('End KM', e == null ? '-' : '${fmtKm(e)} km'),
          _kv('Distance', ok ? '${fmtKm(pv.distanceKm)} km' : '-', key: const ValueKey('cmp-distance')),
          _kv('Rate per KM', _money(rate)),
          _kv('Allowance (estimate)', ok ? (formatInr(pv.amountPaise) ?? '-') : '-', key: const ValueKey('cmp-amount')),
          Padding(padding: const EdgeInsets.only(top: 4), child: Text(context.ui('The final amount is confirmed by the office.'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted))),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final photo = _d.hasPhoto ? _d : null;
    final problem = _kmProblem();
    final ev = _d.evidence();
    final stale = photo != null && !_d.gpsFresh();
    final canSubmit = !_busy && ev != null && problem == null;
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    return Scaffold(
      appBar: AppBar(title: Text(context.ui(widget.title))),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (widget.intro != null) Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(context.ui(widget.intro!), style: small)),
            if (photo != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.file(File(photo.path!), key: const ValueKey('odometer-preview'), height: 180, fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(height: 180, color: Colors.black12, alignment: Alignment.center, child: const Icon(Icons.image_outlined, size: 40))),
                ),
              ),
            OutlinedButton.icon(
              key: const ValueKey('odometer-capture'),
              onPressed: _busy ? null : _capture,
              icon: const Icon(Icons.photo_camera_outlined),
              label: Text(context.ui(photo == null ? 'Take Odometer Photo' : 'Retake Photo')),
            ),
            if (photo != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${context.ui('Captured')}: ${_when(photo.capturedAt!)}', key: const ValueKey('odometer-time'), style: small),
                  Text(
                    stale ? context.ui('The GPS reading is too old. Take the photo again.') : context.uf('GPS location captured (accuracy {0} m)', [photo.accuracy!.round()]),
                    key: const ValueKey('odometer-gps'),
                    style: small?.copyWith(color: stale ? Theme.of(context).colorScheme.error : null),
                  ),
                ]),
              )
            else
              Padding(padding: const EdgeInsets.only(top: 6), child: Text(context.ui('Take the odometer photo with the camera. The GPS location is read at the same time.'), key: const ValueKey('odometer-gps'), style: small)),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('odometer-km'),
              controller: _km,
              enabled: !_busy,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: const [OdometerKmFormatter()],
              onChanged: (t) {
                setState(() => _d = _d.withKm(t));
                _keep();
              },
              decoration: InputDecoration(labelText: context.ui('Odometer reading (KM)'), helperText: context.ui('Type exactly what the odometer shows.'), errorText: problem == null ? null : context.ui(problem)),
            ),
            const SizedBox(height: 10),
            _comparison(),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(context.ui(_error!), key: const ValueKey('travel-error'), style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 14),
            FilledButton(
              key: const ValueKey('travel-submit'),
              onPressed: canSubmit ? _submit : null,
              child: _busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(context.ui(widget.submitLabel)),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Opens the odometer screen; true when the person completed it.
Future<bool> _openOdometer(BuildContext context, TravelOdometerScreen screen) async => await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(builder: (_) => screen)) ?? false;

/// Start Bike Travel (Start with Bike; older Bike / Both): the evidence screen, then [run] with the evidence. Returns true when the call succeeded.
Future<bool> openStartBikeTravel(BuildContext context, TravelController tc, String projectId, Future<bool> Function(OdometerEvidence) run) => _openOdometer(
      context,
      TravelOdometerScreen(
        title: 'Start Bike Travel',
        submitLabel: 'Start Project',
        slot: TravelController.slotOf(projectId, 'start'),
        controller: tc,
        projectId: projectId,
        intro: 'Take a photo of the bike odometer and type the reading. The project starts after this.',
        onSubmit: (ev) async => await run(ev) ? null : (tc.error(projectId) ?? 'Something went wrong. Please try again.'),
      ),
    );

/// End Bike Travel: shows the start photo / reading and the provisional distance + allowance.
Future<bool> openEndBikeTravel(BuildContext context, TravelController tc, String projectId, TravelJourney open, Future<bool> Function(OdometerEvidence) run, {String title = 'End Bike Travel', String submitLabel = 'End Project', required String action}) => _openOdometer(
      context,
      TravelOdometerScreen(
        title: title,
        submitLabel: submitLabel,
        slot: TravelController.slotOf(projectId, action),
        controller: tc,
        projectId: projectId,
        startKm: open.startKm,
        startPhotoId: open.startPhotoId,
        ratePerKm: tc.of(projectId)?.ratePerKm,
        intro: 'Take a photo of the bike odometer and type the reading.',
        onSubmit: (ev) async => await run(ev) ? null : (tc.error(projectId) ?? 'Something went wrong. Please try again.'),
      ),
    );

/// Start Bike Journey / Start Return Bike Journey.
Future<bool> startBikeJourney(BuildContext context, TravelController tc, String projectId, {required bool isReturn}) {
  final kind = isReturn ? 'RETURN' : 'PROJECT';
  return _openOdometer(
    context,
    TravelOdometerScreen(
      title: isReturn ? 'Start Return Bike Journey' : 'Start Bike Journey',
      submitLabel: isReturn ? 'Start Return Journey' : 'Start Journey',
      slot: TravelController.slotOf(projectId, 'journey-start-$kind'),
      controller: tc,
      projectId: projectId,
      intro: 'Take a photo of the bike odometer and type the reading.',
      onSubmit: (ev) async => await tc.startJourney(projectId, kind, ev) ? null : (tc.error(projectId) ?? 'Something went wrong. Please try again.'),
    ),
  );
}

Future<bool> endBikeJourney(BuildContext context, TravelController tc, String projectId, TravelJourney journey) => openEndBikeTravel(
      context,
      tc,
      projectId,
      journey,
      (ev) => tc.endJourney(projectId, journey.id, ev),
      title: journey.isReturn ? 'End Return Bike Journey' : 'End Bike Journey',
      submitLabel: journey.isReturn ? 'End Return Journey' : 'End Journey',
      action: 'journey-end-${journey.id}',
    );

/// Re-captures the START or END reading the office asked to be corrected and submits it.
Future<bool> correctReading(BuildContext context, TravelController tc, String projectId, TravelRecord record) {
  final c = record.correction!;
  final j = record.journeys.where((e) => e.id == c.journeyId);
  final journey = j.isEmpty ? null : j.first;
  final isEnd = c.side == 'END';
  return _openOdometer(
    context,
    TravelOdometerScreen(
      title: isEnd ? 'Correct End Reading' : 'Correct Start Reading',
      submitLabel: 'Send Correction',
      slot: TravelController.slotOf(projectId, 'correct-${c.journeyId}-${c.side}'),
      controller: tc,
      projectId: projectId,
      startKm: isEnd ? journey?.startKm : null,
      startPhotoId: isEnd ? journey?.startPhotoId : null,
      ratePerKm: isEnd ? tc.of(projectId)?.ratePerKm : null,
      intro: c.reason.isEmpty ? 'Take the photo again and type the reading.' : c.reason,
      onSubmit: (ev) async => await tc.correct(projectId, c, record.rev, ev) ? null : (tc.error(projectId) ?? 'Something went wrong. Please try again.'),
    ),
  );
}

/* ---------------------------------------------------------------- card */

/// In-house bike travel card of one project: the bike journeys of a session started with / without the bike (and the older Both),
/// the correction request and (on a completed, locked project) the
/// return travel actions. It never changes the project lock: Start stays disabled and shops stay read only.
class TravelCard extends StatelessWidget {
  const TravelCard({super.key, required this.projectId});
  final String projectId;

  Future<void> _finish(BuildContext context, TravelController tc, TravelRecord r) async {
    var noFurther = false;
    final needsChoice = !r.hasReturnJourney;
    final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, set) => AlertDialog(
              title: Text(ctx.ui('Finish Travel')),
              scrollable: true,
              content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(ctx.ui('Finish the return travel for this project? You cannot add more bike journeys after this.')),
                if (needsChoice)
                  CheckboxListTile(
                    key: const ValueKey('no-further-check'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: noFurther,
                    onChanged: (v) => set(() => noFurther = v == true),
                    title: Text(ctx.ui('No further return bike travel')),
                  ),
              ]),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
                FilledButton(key: const ValueKey('finish-confirm'), onPressed: needsChoice && !noFurther ? null : () => Navigator.pop(ctx, true), child: Text(ctx.ui('Finish Travel'))),
              ],
            ),
          ),
        ) ??
        false;
    if (!ok || !context.mounted) return;
    final done = await tc.finish(projectId, noFurther: needsChoice && noFurther);
    if (!done && context.mounted) _say(context, tc.error(projectId));
  }

  void _say(BuildContext context, String? msg) {
    if (msg == null) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.ui(msg))));
  }

  @override
  Widget build(BuildContext context) {
    final tc = context.watch<TravelController?>();
    final lc = context.watch<ProjectLifecycleController?>();
    final s = tc?.of(projectId);
    final r = s?.record;
    if (tc == null || s == null || r == null) return const SizedBox.shrink();
    final completed = lc?.of(projectId)?.completed ?? false;
    final correction = s.can.correct && r.correction != null;
    final returnCard = completed && (r.returnPending || s.can.declareReturn || s.can.finishTravel || s.can.startReturnJourney || s.can.endReturnJourney);
    // Public Transport (and the older Without Bike) has no bike journeys: no card at all, unless a journey is still open in this
    // session (e.g. opened by the previous app version), which can always be ended. The server enforces the same rule.
    final journeyCard = (TravelMode.allowsJourneys(s.sessionMode) || (s.activeJourney != null && s.can.endProjectJourney)) && !completed && !r.returnPending;
    // Journeys only while the project session runs (an open journey can always be ended); starting / ending one never ends the project.
    final journeyActions = journeyCard && ((lc?.of(projectId)?.started ?? false) || s.activeJourney != null);
    if (!correction && !returnCard && !journeyCard) return const SizedBox.shrink();
    final busy = tc.busy(projectId);
    final err = tc.error(projectId);
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    final open = s.activeJourney;

    Widget act(Key key, IconData icon, String label, bool enabled, Future<void> Function() run) => OutlinedButton.icon(key: key, onPressed: busy || !enabled ? null : run, icon: Icon(icon, size: 18), label: Text(context.ui(label)));

    final actions = <Widget>[
      if (journeyActions)
        if (open == null)
          act(const ValueKey('travel-journey-start'), Icons.play_arrow, 'Start Bike Journey', s.can.startProjectJourney && !s.blockedByOtherProject, () async {
            await startBikeJourney(context, tc, projectId, isReturn: false);
          })
        else
          act(const ValueKey('travel-journey-end'), Icons.stop_circle_outlined, 'End Bike Journey', s.can.endProjectJourney, () async {
            await endBikeJourney(context, tc, projectId, open);
          }),
      if (returnCard) ...[
        if (s.can.declareReturn && !r.returnPending) act(const ValueKey('travel-declare'), Icons.flag_outlined, 'Return Travel Pending', true, () async {
          final done = await tc.declareReturn(projectId);
          if (context.mounted) _say(context, done ? null : tc.error(projectId));
        }),
        act(const ValueKey('travel-return-start'), Icons.play_arrow, 'Start Return Bike Journey', s.can.startReturnJourney, () async {
          await startBikeJourney(context, tc, projectId, isReturn: true);
        }),
        act(const ValueKey('travel-return-end'), Icons.stop_circle_outlined, 'End Return Bike Journey', s.can.endReturnJourney && open != null, () async {
          await endBikeJourney(context, tc, projectId, open!);
        }),
        act(const ValueKey('travel-finish'), Icons.check_circle_outline, 'Finish Travel', s.can.finishTravel, () => _finish(context, tc, r)),
      ],
    ];
    final closed = r.closed;
    return Card(
      key: const ValueKey('travel-card'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(returnCard ? Icons.verified_outlined : Icons.two_wheeler, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(context.ui(returnCard ? 'Recce Completed' : 'Bike Travel'), style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          if (returnCard) Padding(padding: const EdgeInsets.only(top: 2), child: Text(context.ui(r.returnPending ? 'Return Travel Pending' : 'Return travel can be recorded'), key: const ValueKey('travel-return-status'), style: const TextStyle(color: AdinnColors.warning, fontWeight: FontWeight.w600))),
          Padding(padding: const EdgeInsets.only(top: 4), child: Text('${context.ui('Mode')}: ${context.ui(travelModeLabel(s.sessionMode ?? r.mode))}', style: small)),
          if (!completed)
            Text(
              open == null ? context.ui('No bike journey is open') : context.uf('Journey in progress. Start reading {0} km', [open.startKm == null ? '-' : fmtKm(open.startKm!)]),
              key: const ValueKey('travel-journey-status'),
              style: small,
            ),
          if (journeyCard && open == null && s.blockedByOtherProject)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(context.ui('A bike journey is open in another project. End it there first.'), key: const ValueKey('travel-blocked-other'), style: const TextStyle(color: AdinnColors.warning, fontWeight: FontWeight.w600)),
            ),
          if (correction)
            Container(
              key: const ValueKey('travel-correction'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: AdinnColors.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(context.ui('Correction requested'), style: const TextStyle(fontWeight: FontWeight.w700)),
                if (r.correction!.reason.isNotEmpty) Text(r.correction!.reason),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  key: const ValueKey('travel-correct'),
                  onPressed: busy ? null : () => correctReading(context, tc, projectId, r),
                  icon: const Icon(Icons.photo_camera_outlined, size: 18),
                  label: Text(context.ui(r.correction!.side == 'END' ? 'Capture End Reading Again' : 'Capture Start Reading Again')),
                ),
              ]),
            ),
          if (actions.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 8, runSpacing: 6, children: actions)),
          if (closed.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final j in closed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '${context.ui(j.isReturn ? 'Return Journey' : 'Journey')} ${j.seq}: ${j.startKm == null ? '-' : fmtKm(j.startKm!)} → ${j.endKm == null ? '-' : fmtKm(j.endKm!)} km · ${j.distanceKm == null ? '-' : fmtKm(j.distanceKm!)} km${j.amount == null ? '' : ' · ${_money(j.amount!)}'}',
                  key: ValueKey('journey-${j.id}'),
                  style: small,
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('${context.ui('Total')}: ${fmtKm(r.distanceKm)} km · ${_money(r.amount)}', key: const ValueKey('travel-totals'), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ],
          if (err != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(context.ui(err), style: TextStyle(color: Theme.of(context).colorScheme.error))),
        ]),
      ),
    );
  }
}

/// Project list: projects whose return bike travel is still pending (or whose reading needs a correction). Loaded when the list
/// opens and refreshed with it, so the card is back after a sign out and sign in.
class PendingTravelBanner extends StatefulWidget {
  const PendingTravelBanner({super.key, required this.onOpen});
  final void Function(TravelPendingItem item) onOpen;

  @override
  State<PendingTravelBanner> createState() => _PendingTravelBannerState();
}

class _PendingTravelBannerState extends State<PendingTravelBanner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && isInHouseTravelUser(context)) context.read<TravelController>().loadPending();
    });
  }

  @override
  Widget build(BuildContext context) {
    final tc = context.watch<TravelController?>();
    if (tc == null || tc.pending.isEmpty || context.read<LiveAuthController?>()?.user?.role != LiveRole.recceExecutive) return const SizedBox.shrink();
    return Column(key: const ValueKey('pending-travel'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final i in tc.pending)
        Card(
          color: AdinnColors.warning.withValues(alpha: 0.10),
          child: ListTile(
            key: ValueKey('pending-travel-${i.projectId}'),
            dense: true,
            leading: const Icon(Icons.two_wheeler),
            title: Text(i.code.isEmpty ? i.name : i.code, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(context.ui(i.state.can.correct && i.state.record?.correction != null ? 'Correction requested' : 'Return Travel Pending')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => widget.onOpen(i),
          ),
        ),
      const SizedBox(height: 6),
    ]);
  }
}
