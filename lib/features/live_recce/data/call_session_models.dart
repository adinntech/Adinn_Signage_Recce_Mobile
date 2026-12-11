import 'recce_models.dart' show Json;

/// What the server answers for `GET /recce/call-sessions/config`.
class CallConfig {
  const CallConfig({required this.consentVersion, required this.consentEn, required this.consentTa, required this.maxVoiceSeconds, required this.nativeDetectionEnabled});
  final String consentVersion;
  final String consentEn;
  final String consentTa;
  final int maxVoiceSeconds;
  final bool nativeDetectionEnabled;

  /// Used when the server cannot be reached: the same wording the server ships by default (final wording is pending approval).
  static const fallback = CallConfig(
    consentVersion: 'draft-1',
    consentEn: "This call may be recorded using the phone's native call-recording feature for Recce verification and service-quality purposes. Recording availability depends on the device and applicable permissions.",
    consentTa: 'இந்த call Recce verification மற்றும் service quality purpose-க்கு phone-இன் native recording feature மூலமாக record ஆகலாம். Recording availability device மற்றும் permission-ஐ பொறுத்தது.',
    maxVoiceSeconds: 300,
    nativeDetectionEnabled: false,
  );

  factory CallConfig.fromJson(Json j) {
    final c = (j['consent'] as Map?) ?? const {};
    final t = (c['text'] as Map?) ?? const {};
    return CallConfig(
      consentVersion: '${c['version'] ?? fallback.consentVersion}',
      consentEn: '${t['en'] ?? fallback.consentEn}',
      consentTa: '${t['ta'] ?? fallback.consentTa}',
      maxVoiceSeconds: (j['maxVoiceSummarySeconds'] as num?)?.toInt() ?? 300,
      nativeDetectionEnabled: j['nativeDetectionEnabled'] == true,
    );
  }
}

/// The call outcomes the person picks after the call (server enum value, English label).
const callOutcomes = <(String, String)>[
  ('ANSWERED', 'Owner answered'),
  ('NOT_ANSWERED', 'Not answered'),
  ('BUSY', 'Busy'),
  ('UNREACHABLE', 'Number unreachable'),
  ('WRONG_NUMBER', 'Wrong number'),
  ('REJECTED', 'Call rejected'),
  ('RESCHEDULE_REQUESTED', 'Reschedule requested'),
  ('OTHER', 'Other'),
];
const callDetailOutcomes = {'ANSWERED', 'RESCHEDULE_REQUESTED'};

/// A call session as the phone keeps it (server id + what the screen shows). The phone number is only ever the masked one.
class CallSessionInfo {
  const CallSessionInfo({required this.id, required this.siteId, required this.projectCode, required this.projectName, required this.shopName, required this.siteCode, required this.phoneMasked, required this.startedAt, this.status = 'recording_pending'});
  final String id;
  final String siteId;
  final String projectCode;
  final String projectName;
  final String shopName;
  final String siteCode;
  final String phoneMasked;
  final DateTime startedAt;
  final String status;

  factory CallSessionInfo.fromJson(Json j) {
    final p = (j['project'] as Map?) ?? const {};
    final s = (j['shop'] as Map?) ?? const {};
    return CallSessionInfo(
      id: '${j['id']}',
      siteId: '${s['id'] ?? ''}',
      projectCode: '${p['code'] ?? ''}',
      projectName: '${p['name'] ?? ''}',
      shopName: '${s['name'] ?? s['siteCode'] ?? ''}',
      siteCode: '${s['siteCode'] ?? ''}',
      phoneMasked: '${j['phoneMasked'] ?? ''}',
      startedAt: DateTime.tryParse('${j['callStartedAt']}')?.toLocal() ?? DateTime.now(),
      status: '${j['recordingStatus'] ?? 'recording_pending'}',
    );
  }

  Json toJson() => {
        'id': id,
        'project': {'code': projectCode, 'name': projectName},
        'shop': {'id': siteId, 'name': shopName, 'siteCode': siteCode},
        'phoneMasked': phoneMasked,
        'callStartedAt': startedAt.toUtc().toIso8601String(),
        'recordingStatus': status,
      };
}

/// The answer to the post-call questions, ready to send.
class CallOutcomeInput {
  const CallOutcomeInput({required this.outcome, this.callEndedAt, this.ownerAvailability, this.reccePermission, this.preferredVisitDate, this.preferredVisitTime, this.notes = ''});
  final String outcome;
  final DateTime? callEndedAt;
  final String? ownerAvailability;
  final bool? reccePermission;
  final DateTime? preferredVisitDate;
  final String? preferredVisitTime;
  final String notes;

  bool get detailed => callDetailOutcomes.contains(outcome);

  Json toJson() => {
        'outcome': outcome,
        if (callEndedAt != null) 'callEndedAt': callEndedAt!.toUtc().toIso8601String(),
        if (detailed && (ownerAvailability ?? '').trim().isNotEmpty) 'ownerAvailability': ownerAvailability!.trim(),
        if (detailed && reccePermission != null) 'reccePermission': reccePermission,
        if (detailed && preferredVisitDate != null) 'preferredVisitDate': preferredVisitDate!.toIso8601String().substring(0, 10),
        if (detailed && (preferredVisitTime ?? '').trim().isNotEmpty) 'preferredVisitTime': preferredVisitTime!.trim(),
        if (notes.trim().isNotEmpty) 'notes': notes.trim(),
      };

  static CallOutcomeInput fromJson(Json j) => CallOutcomeInput(
        outcome: '${j['outcome']}',
        callEndedAt: DateTime.tryParse('${j['callEndedAt']}'),
        ownerAvailability: j['ownerAvailability'] as String?,
        reccePermission: j['reccePermission'] as bool?,
        preferredVisitDate: DateTime.tryParse('${j['preferredVisitDate']}'),
        preferredVisitTime: j['preferredVisitTime'] as String?,
        notes: '${j['notes'] ?? ''}',
      );
}

/// Where a saved post-call answer (and its voice summary) is on its way to the server.
enum CallSyncStatus { queued, sending, failed }

/// One post-call answer + optional voice summary waiting to reach the server. Saved on the phone, so it survives a restart / no network.
class PendingCall {
  PendingCall({required this.session, required this.outcome, required this.userId, this.voicePath, this.voiceSeconds, this.voiceSha256, required this.voiceKey, this.outcomeSent = false, this.status = CallSyncStatus.queued, this.error, this.retryable = true});
  final CallSessionInfo session;
  final CallOutcomeInput outcome;

  /// The login that made the call: a different login never sends it.
  final String userId;
  final String? voicePath;
  final int? voiceSeconds;
  final String? voiceSha256;

  /// Same key for every retry of this summary, so a lost reply never stores it twice.
  final String voiceKey;
  bool outcomeSent;
  CallSyncStatus status;
  String? error;
  bool retryable;

  Json toJson() => {
        'session': session.toJson(),
        'outcome': {...outcome.toJson(), 'callEndedAt': outcome.callEndedAt?.toUtc().toIso8601String()},
        'userId': userId,
        'voicePath': voicePath,
        'voiceSeconds': voiceSeconds,
        'voiceSha256': voiceSha256,
        'voiceKey': voiceKey,
        'outcomeSent': outcomeSent,
      };

  static PendingCall? fromJson(Json j) {
    try {
      return PendingCall(
        session: CallSessionInfo.fromJson(Map<String, dynamic>.from(j['session'] as Map)),
        outcome: CallOutcomeInput.fromJson(Map<String, dynamic>.from(j['outcome'] as Map)),
        userId: '${j['userId']}',
        voicePath: j['voicePath'] as String?,
        voiceSeconds: (j['voiceSeconds'] as num?)?.toInt(),
        voiceSha256: j['voiceSha256'] as String?,
        voiceKey: '${j['voiceKey']}',
        outcomeSent: j['outcomeSent'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}
