/// A file the phone's own call recorder left in the folder the person chose (metadata only).
class NativeCandidate {
  const NativeCandidate({required this.uri, required this.name, required this.modifiedAt, required this.size, this.durationSeconds, this.folder});

  /// Length and folder when the phone's media index already knows them (automatic search).
  final int? durationSeconds;
  final String? folder;
  final String uri;
  final String name;
  final DateTime modifiedAt;
  final int size;
}

/// Why a candidate was accepted: at least [minSignals] of these must hold, otherwise nothing is uploaded (the call goes to review).
enum MatchSignal { sessionWindow, createdInCallRange, durationMatch, phoneInName }

const nativeMinSignals = 3;

/// Decides whether ONE recording file belongs to a call. Personal / unrelated audio never matches: it must have been created inside the
/// call window (start .. end + [grace]) AND (its length agrees with the call duration, or the shop number is in the name). Several files
/// that fit equally well = ambiguous = no match.
/// [sessionStart] / [sessionEnd] come from the call session; [durationSeconds] is the call length when reliably known.
List<MatchSignal> matchSignals(NativeCandidate c, {required DateTime sessionStart, required DateTime sessionEnd, int? durationSeconds, int? fileSeconds, String? phoneDigits, Duration grace = const Duration(minutes: 3)}) {
  final out = <MatchSignal>[];
  if (!c.modifiedAt.isBefore(sessionStart) && !c.modifiedAt.isAfter(sessionEnd.add(grace))) {
    out..add(MatchSignal.sessionWindow)..add(MatchSignal.createdInCallRange);
  }
  if (durationSeconds != null && fileSeconds != null && (durationSeconds - fileSeconds).abs() <= 15 + durationSeconds * 0.25) out.add(MatchSignal.durationMatch);
  final d = (phoneDigits ?? '').replaceAll(RegExp(r'\D'), '');
  if (d.length >= 6 && c.name.replaceAll(RegExp(r'\D'), '').contains(d.substring(d.length - 6))) out.add(MatchSignal.phoneInName);
  return out;
}

/// The single confident match, or null (none, too weak, or more than one equally good candidate).
(NativeCandidate, List<MatchSignal>)? pickNativeMatch(List<NativeCandidate> candidates, {required DateTime sessionStart, required DateTime sessionEnd, int? durationSeconds, Map<String, int> fileSeconds = const {}, String? phoneDigits}) {
  final scored = <(NativeCandidate, List<MatchSignal>)>[];
  for (final c in candidates) {
    final s = matchSignals(c, sessionStart: sessionStart, sessionEnd: sessionEnd, durationSeconds: durationSeconds, fileSeconds: fileSeconds[c.uri], phoneDigits: phoneDigits);
    if (s.length >= nativeMinSignals) scored.add((c, s));
  }
  if (scored.length != 1) return null;
  return scored.single;
}
