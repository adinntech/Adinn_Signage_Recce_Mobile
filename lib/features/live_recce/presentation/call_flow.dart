import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../l10n/l10n.dart';
import '../data/call_session_controller.dart';
import '../data/call_session_models.dart';

/// "This call may be recorded ..." notice. The person must press Continue before the session is created and the dialer opens.
/// Pressing Continue only records that the NOTICE was shown and acknowledged; nothing assumes the shop owner agreed.
Future<bool> confirmCallNotice(BuildContext context, CallConfig config) async {
  final text = context.isTamil ? config.consentTa : config.consentEn;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      key: const ValueKey('call-notice'),
      title: Text(c.ui('Call notice')),
      content: Text(text, key: const ValueKey('call-notice-text')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(c.ui('Cancel'))),
        FilledButton(key: const ValueKey('call-notice-continue'), onPressed: () => Navigator.pop(c, true), child: Text(c.ui('Continue'))),
      ],
    ),
  );
  return ok == true;
}

/// Opens the phone's own call settings (where its call recording is switched on). The app cannot switch it on by itself.
Future<void> openDialerCallSettings() async {
  try {
    await const MethodChannel('adinn/call_recording').invokeMethod<bool>('openDialerSettings');
  } catch (_) {}
}

/// The post-call confirmation. Returns true when the answer was saved on the phone (sending continues in the background).
Future<bool> showPostCallSheet(BuildContext context, CallSessionController calls, CallSessionInfo session) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => PostCallSheet(calls: calls, session: session),
  );
  return saved == true;
}

class PostCallSheet extends StatefulWidget {
  const PostCallSheet({super.key, required this.calls, required this.session});
  final CallSessionController calls;
  final CallSessionInfo session;

  @override
  State<PostCallSheet> createState() => _PostCallSheetState();
}

class _PostCallSheetState extends State<PostCallSheet> {
  String? _outcome;
  final _availability = TextEditingController();
  final _notes = TextEditingController();
  bool? _permission;
  DateTime? _visitDate;
  TimeOfDay? _visitTime;
  String? _voicePath;
  int _voiceSeconds = 0;
  bool _saving = false;
  String? _error;

  bool get _detailed => callDetailOutcomes.contains(_outcome);

  @override
  void dispose() {
    _availability.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_outcome == null || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final t = _visitTime;
      await widget.calls.saveAnswer(
        widget.session,
        CallOutcomeInput(
          outcome: _outcome!,
          callEndedAt: widget.calls.now,
          ownerAvailability: _availability.text,
          reccePermission: _permission,
          preferredVisitDate: _visitDate,
          preferredVisitTime: t == null ? null : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}',
          notes: _notes.text,
        ),
        voicePath: _voicePath,
        voiceSeconds: _voiceSeconds,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e is Exception ? '$e' : context.ui('Could not save. Try again.');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: ListView(
        key: const ValueKey('post-call-sheet'),
        shrinkWrap: true,
        children: [
          Row(children: [
            Expanded(child: Text(context.ui('Call details'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            // "Later" keeps the unfinished call: "Add call details" under the Call button opens this sheet again.
            TextButton(key: const ValueKey('call-later'), onPressed: _saving ? null : () => Navigator.pop(context, false), child: Text(context.ui('Later'))),
          ]),
          const SizedBox(height: 8),
          InfoRow(context.ui('Project'), '${s.projectCode} · ${s.projectName}'),
          InfoRow(context.ui('Shop'), '${s.siteCode} · ${s.shopName}'),
          InfoRow(context.ui('Phone'), s.phoneMasked),
          InfoRow(context.ui('Call ID'), s.id),
          InfoRow(context.ui('Call started'), fmtDateTime(s.startedAt)),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: const ValueKey('call-outcome'),
            initialValue: _outcome,
            isExpanded: true,
            decoration: InputDecoration(labelText: '${context.ui('Call outcome')} *'),
            items: [for (final o in callOutcomes) DropdownMenuItem(value: o.$1, child: Text(context.ui(o.$2)))],
            onChanged: _saving ? null : (v) => setState(() => _outcome = v),
          ),
          if (_detailed) ...[
            const SizedBox(height: 10),
            TextField(key: const ValueKey('call-availability'), controller: _availability, maxLength: 200, decoration: InputDecoration(labelText: context.ui('Owner availability'))),
            Text(context.ui('Recce permission granted'), style: const TextStyle(fontWeight: FontWeight.w600)),
            Wrap(spacing: 8, children: [
              ChoiceChip(key: const ValueKey('call-perm-yes'), label: Text(context.ui('Yes')), selected: _permission == true, onSelected: (_) => setState(() => _permission = true)),
              ChoiceChip(key: const ValueKey('call-perm-no'), label: Text(context.ui('No')), selected: _permission == false, onSelected: (_) => setState(() => _permission = false)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('call-visit-date'),
                  icon: const Icon(Icons.event_outlined),
                  label: Text(_visitDate == null ? context.ui('Preferred visit date') : fmtDate(_visitDate!)),
                  onPressed: () async {
                    final now = DateTime.now();
                    final d = await showDatePicker(context: context, initialDate: now, firstDate: now, lastDate: now.add(const Duration(days: 365)));
                    if (d != null) setState(() => _visitDate = d);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('call-visit-time'),
                  icon: const Icon(Icons.schedule),
                  label: Text(_visitTime == null ? context.ui('Preferred visit time') : _visitTime!.format(context)),
                  onPressed: () async {
                    final t = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 10, minute: 0));
                    if (t != null) setState(() => _visitTime = t);
                  },
                ),
              ),
            ]),
          ],
          const SizedBox(height: 8),
          TextField(key: const ValueKey('call-notes'), controller: _notes, maxLength: 1000, minLines: 2, maxLines: 4, decoration: InputDecoration(labelText: context.ui('Notes'))),
          if (_detailed) ...[
            const SizedBox(height: 4),
            // Native recording detection is off until a real-device test passes, so the summary is always offered (never called a recording).
            Text(context.ui('Call recording is unavailable on this device. Please record a short voice summary of the conversation.'), key: const ValueKey('call-summary-note'), style: const TextStyle(fontSize: 13, color: AdinnColors.muted)),
            TextButton.icon(key: const ValueKey('call-open-settings'), onPressed: () => unawaited(openDialerCallSettings()), icon: const Icon(Icons.settings_phone_outlined, size: 18), label: Text(context.ui("Turn on the phone's automatic call recording"))),
            const SizedBox(height: 2),
            CallVoiceRecorder(
              maxSeconds: widget.calls.config.maxVoiceSeconds,
              enabled: !_saving,
              onChanged: (path, seconds) => setState(() {
                _voicePath = path;
                _voiceSeconds = seconds;
              }),
            ),
          ] else if (_outcome != null)
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(context.ui('A voice summary is optional for this outcome.'), style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted))),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: const TextStyle(color: AdinnColors.redDark))),
          if (_detailed && _voicePath == null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(context.ui('Record the voice summary to save this call.'), key: const ValueKey('call-summary-required'), style: const TextStyle(fontSize: 12.5, color: AdinnColors.redDark))),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('call-save'),
            onPressed: _outcome == null || _saving || (_detailed && _voicePath == null) ? null : _save,
            icon: _saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.check_circle_outline),
            label: Text(context.ui('Save call details')),
          ),
        ],
      ),
    );
  }
}

/// In-app recorder for the Voice Summary. The microphone is asked for (and opened) only when Start is pressed, never in the background;
/// it stops by itself at [maxSeconds]. Start, Stop, Play, Re-record; the file is the person's own recording made after the call
/// (there is no way to pick an existing audio file). Calls [onChanged] with the finished file (or null after Re-record / Delete).
class CallVoiceRecorder extends StatefulWidget {
  const CallVoiceRecorder({super.key, required this.maxSeconds, required this.onChanged, this.enabled = true});
  final int maxSeconds;
  final bool enabled;
  final void Function(String? path, int seconds) onChanged;

  @override
  State<CallVoiceRecorder> createState() => _CallVoiceRecorderState();
}

class _CallVoiceRecorderState extends State<CallVoiceRecorder> {
  AudioRecorder? _recorder;
  AudioPlayer? _player;
  String? _recordingPath;
  String? _file;
  int _seconds = 0;
  Timer? _ticker;
  bool _playing = false;

  bool get _recording => _recordingPath != null;

  @override
  void dispose() {
    _ticker?.cancel();
    if (_recording) _recorder?.cancel(); // an unfinished take is discarded
    _recorder?.dispose();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final status = await Permission.microphone.request();
    if (!mounted) return;
    if (!status.isGranted) {
      showSnack(context, context.ui('Microphone permission is needed to record the voice summary'), error: true);
      if (status.isPermanentlyDenied) await openAppSettings();
      return;
    }
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory('${base.path}${Platform.pathSeparator}call_voice');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final path = '${dir.path}${Platform.pathSeparator}voice-summary-${DateTime.now().millisecondsSinceEpoch}.m4a';
      _recorder ??= AudioRecorder();
      await _recorder!.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: path);
      if (!mounted) return;
      setState(() {
        _recordingPath = path;
        _seconds = 0;
      });
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _seconds++);
        if (_seconds >= widget.maxSeconds) unawaited(_stop());
      });
    } catch (_) {
      if (mounted) showSnack(context, context.ui('Could not start recording'), error: true);
    }
  }

  Future<void> _stop() async {
    _ticker?.cancel();
    String? path;
    try {
      path = await _recorder?.stop() ?? _recordingPath;
    } catch (_) {
      path = null;
      if (mounted) showSnack(context, context.ui('The recording was interrupted. Record it again.'), error: true);
    }
    final secs = _seconds;
    if (!mounted) return;
    setState(() => _recordingPath = null);
    final f = path == null ? null : File(path);
    if (f == null || !f.existsSync() || f.lengthSync() < 512 || secs < 1) {
      if (f != null && f.existsSync()) f.deleteSync();
      if (path != null) showSnack(context, context.ui('The recording is empty. Record it again.'), error: true);
      return;
    }
    setState(() => _file = path);
    widget.onChanged(path, secs);
  }

  Future<void> _play() async {
    final p = _file;
    if (p == null) return;
    _player ??= AudioPlayer();
    if (_playing) {
      await _player!.stop();
      if (mounted) setState(() => _playing = false);
      return;
    }
    _player!.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = false);
    });
    await _player!.play(DeviceFileSource(p));
    if (mounted) setState(() => _playing = true);
  }

  void _redo() {
    final p = _file;
    _player?.stop();
    if (p != null) {
      try {
        File(p).deleteSync();
      } catch (_) {}
    }
    setState(() {
      _file = null;
      _playing = false;
      _seconds = 0;
    });
    widget.onChanged(null, 0);
  }

  @override
  Widget build(BuildContext context) {
    if (_recording) {
      return Row(children: [
        const Icon(Icons.fiber_manual_record, color: AdinnColors.red, size: 16),
        const SizedBox(width: 6),
        Text('${fmtDuration(Duration(seconds: _seconds))} / ${fmtDuration(Duration(seconds: widget.maxSeconds))}', key: const ValueKey('voice-timer')),
        const Spacer(),
        FilledButton.icon(key: const ValueKey('voice-stop'), onPressed: _stop, icon: const Icon(Icons.stop), label: Text(context.ui('Stop'))),
      ]);
    }
    if (_file != null) {
      return Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Chip(avatar: const Icon(Icons.mic, size: 16), label: Text('${context.ui('Voice Summary')} · ${fmtDuration(Duration(seconds: _seconds))}')),
        OutlinedButton.icon(key: const ValueKey('voice-play'), onPressed: widget.enabled ? _play : null, icon: Icon(_playing ? Icons.stop : Icons.play_arrow), label: Text(context.ui(_playing ? 'Stop' : 'Play'))),
        TextButton.icon(key: const ValueKey('voice-redo'), onPressed: widget.enabled ? _redo : null, icon: const Icon(Icons.replay), label: Text(context.ui('Re-record'))),
      ]);
    }
    return OutlinedButton.icon(key: const ValueKey('voice-start'), onPressed: widget.enabled ? _start : null, icon: const Icon(Icons.mic_none), label: Text(context.ui('Start recording')));
  }
}

/// Small status line under the Call button: an unfinished call, or an answer / voice summary on its way (retry when it failed).
class CallStatusLine extends StatelessWidget {
  const CallStatusLine({super.key, required this.calls, required this.siteId, required this.onAddDetails});
  final CallSessionController calls;
  final String siteId;
  final VoidCallback onAddDetails;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: calls,
      builder: (context, _) {
        final open = calls.activeFor(siteId);
        final pending = calls.pendingFor(siteId);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (open != null)
            TextButton.icon(key: const ValueKey('call-add-details'), onPressed: onAddDetails, icon: const Icon(Icons.edit_note), label: Text(context.ui('Add call details'))),
          for (final p in pending)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(children: [
                Icon(p.status == CallSyncStatus.failed ? Icons.error_outline : Icons.cloud_upload_outlined, size: 16, color: p.status == CallSyncStatus.failed ? AdinnColors.redDark : AdinnColors.muted),
                const SizedBox(width: 6),
                Expanded(child: Text(context.ui(p.status == CallSyncStatus.failed ? 'Upload failed' : 'Upload pending'), key: const ValueKey('call-sync-status'), style: const TextStyle(fontSize: 12.5))),
                if (p.status == CallSyncStatus.failed && p.retryable) TextButton(key: const ValueKey('call-retry'), onPressed: () => calls.retry(p.session.id), child: Text(context.ui('Retry'))),
              ]),
            ),
        ]);
      },
    );
  }
}
