/// Result of the server-side GST portal check of one number (kept on the shop
/// so both the Combined and the Separate PDF can print it, also offline).
/// Never blocks the recce: UNAVAILABLE just means "could not be checked".
class GstCheck {
  const GstCheck({
    required this.gstin,
    required this.state,
    this.legalName = '',
    this.tradeName = '',
    this.status = '',
    this.message = '',
    this.checkedAt,
  });

  final String gstin;

  /// VERIFIED, INACTIVE, NOT_FOUND or UNAVAILABLE.
  final String state;
  final String legalName;
  final String tradeName;
  final String status;
  final String message;
  final DateTime? checkedAt;

  bool get isVerified => state == 'VERIFIED';

  factory GstCheck.fromJson(Map<String, dynamic> j) => GstCheck(
    gstin: '${j['gstin'] ?? ''}',
    state: '${j['state'] ?? 'UNAVAILABLE'}',
    legalName: '${j['legalName'] ?? ''}',
    tradeName: '${j['tradeName'] ?? ''}',
    status: '${j['status'] ?? ''}',
    message: '${j['message'] ?? ''}',
    checkedAt: DateTime.tryParse('${j['checkedAt'] ?? ''}'),
  );

  Map<String, dynamic> toJson() => {
    'gstin': gstin,
    'state': state,
    'legalName': legalName,
    'tradeName': tradeName,
    'status': status,
    'message': message,
    if (checkedAt != null) 'checkedAt': checkedAt!.toIso8601String(),
  };

  /// Lines for the report. [tamil] only switches the labels / verdict words;
  /// legal name and trade name are data and stay as the portal returned them.
  List<List<String>> reportRows({required bool tamil}) {
    final verdict = switch (state) {
      'VERIFIED' => tamil ? 'GST போர்டலில் சரிபார்க்கப்பட்டது (Active)' : 'Verified on GST portal (Active)',
      'INACTIVE' => tamil ? 'GST போர்டலில் உள்ளது – நிலை: $status' : 'Found on GST portal – status: $status',
      'NOT_FOUND' => tamil ? 'GST போர்டலில் கிடைக்கவில்லை' : 'Not found on GST portal',
      _ => tamil ? 'சரிபார்க்க முடியவில்லை (வடிவம் மட்டும் சரிபார்க்கப்பட்டது)' : 'Could not be verified (format check only)',
    };
    return [
      [tamil ? 'GST சரிபார்ப்பு' : 'GST verification', verdict],
      if (legalName.isNotEmpty) [tamil ? 'சட்டப்பூர்வ பெயர்' : 'GST legal name', legalName],
      if (tradeName.isNotEmpty) [tamil ? 'வர்த்தகப் பெயர்' : 'GST trade name', tradeName],
    ];
  }
}

/// Optional GST identification number helpers. Pure Dart.
///
/// Validation checks the published 15-character FORMAT only; it cannot (and
/// must not claim to) prove that the number is actually registered.
class Gst {
  Gst._();

  static final _format = RegExp(r'^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$');

  /// Upper-case, all whitespace removed.
  static String normalize(String input) =>
      input.replaceAll(RegExp(r'\s+'), '').toUpperCase();

  /// True when [input] is empty (optional) or has a valid GSTIN format.
  static bool isAcceptable(String input) {
    final n = normalize(input);
    return n.isEmpty || _format.hasMatch(n);
  }

  /// Error text for the form (null = fine, including empty).
  static String? error(String input) =>
      isAcceptable(input) ? null : 'Enter a 15-character GST number';
}
