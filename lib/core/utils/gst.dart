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
    this.pan = '',
    this.address = '',
    this.entityType = '',
    this.registeredOn = '',
    this.stateName = '',
  });

  final String gstin;

  /// VERIFIED, INACTIVE, NOT_FOUND or UNAVAILABLE.
  final String state;
  final String legalName;
  final String tradeName;
  final String status;
  final String message;
  final DateTime? checkedAt;

  /// More of the registration, when the server knows it (empty otherwise).
  final String pan;
  final String address;
  final String entityType;
  final String registeredOn;

  /// State read from the number itself, e.g. "Tamil Nadu (33)" (also filled when the portal could not be asked).
  final String stateName;

  bool get isVerified => state == 'VERIFIED';

  factory GstCheck.fromJson(Map<String, dynamic> j) => GstCheck(
    gstin: '${j['gstin'] ?? ''}',
    state: '${j['state'] ?? 'UNAVAILABLE'}',
    legalName: '${j['legalName'] ?? ''}',
    tradeName: '${j['tradeName'] ?? ''}',
    status: '${j['status'] ?? ''}',
    message: '${j['message'] ?? ''}',
    checkedAt: DateTime.tryParse('${j['checkedAt'] ?? ''}'),
    pan: '${j['pan'] ?? ''}',
    address: '${j['address'] ?? ''}',
    entityType: '${j['entityType'] ?? ''}',
    registeredOn: '${j['registrationDate'] ?? ''}',
    stateName: '${j['stateName'] ?? ''}',
  );

  Map<String, dynamic> toJson() => {
    'gstin': gstin,
    'state': state,
    'legalName': legalName,
    'tradeName': tradeName,
    'status': status,
    'message': message,
    if (checkedAt != null) 'checkedAt': checkedAt!.toIso8601String(),
    if (pan.isNotEmpty) 'pan': pan,
    if (address.isNotEmpty) 'address': address,
    if (entityType.isNotEmpty) 'entityType': entityType,
    if (registeredOn.isNotEmpty) 'registrationDate': registeredOn,
    if (stateName.isNotEmpty) 'stateName': stateName,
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
      if (pan.isNotEmpty) ['PAN', pan],
      if (entityType.isNotEmpty) [tamil ? 'நிறுவன வகை' : 'GST entity type', entityType],
      if (address.isNotEmpty) [tamil ? 'GST முகவரி' : 'GST address', address],
      if (status.isNotEmpty) [tamil ? 'GST நிலை' : 'GST status', status],
    ];
  }
}

/// Optional GST identification number helpers. Pure Dart.
///
/// Validation checks the published 15-character FORMAT, a known state code and the
/// check character (the 15th character is calculated from the first 14). It cannot
/// (and must not claim to) prove that the number is actually registered: that is
/// the portal check ([GstCheck]).
class Gst {
  Gst._();

  static final _format = RegExp(r'^\d{2}[A-Z]{5}\d{4}[A-Z][1-9A-Z]Z[0-9A-Z]$');
  static const _chars = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';

  /// GST state / UT codes (first two digits).
  static const states = <String, String>{
    '01': 'Jammu & Kashmir', '02': 'Himachal Pradesh', '03': 'Punjab', '04': 'Chandigarh', '05': 'Uttarakhand',
    '06': 'Haryana', '07': 'Delhi', '08': 'Rajasthan', '09': 'Uttar Pradesh', '10': 'Bihar', '11': 'Sikkim',
    '12': 'Arunachal Pradesh', '13': 'Nagaland', '14': 'Manipur', '15': 'Mizoram', '16': 'Tripura', '17': 'Meghalaya',
    '18': 'Assam', '19': 'West Bengal', '20': 'Jharkhand', '21': 'Odisha', '22': 'Chhattisgarh', '23': 'Madhya Pradesh',
    '24': 'Gujarat', '26': 'Dadra & Nagar Haveli and Daman & Diu', '27': 'Maharashtra', '29': 'Karnataka', '30': 'Goa',
    '31': 'Lakshadweep', '32': 'Kerala', '33': 'Tamil Nadu', '34': 'Puducherry', '35': 'Andaman & Nicobar Islands',
    '36': 'Telangana', '37': 'Andhra Pradesh', '38': 'Ladakh', '97': 'Other Territory', '99': 'Centre Jurisdiction',
  };

  /// What a drawing / report prints for the shop's optional GST number: the saved value, or `-` when it is
  /// null, empty or only whitespace. Never prints `null`; the number itself is never translated.
  static String display(String? value) {
    final v = (value ?? '').trim();
    return v.isEmpty ? '-' : v;
  }

  /// The line printed below the Site Details Summary, e.g. `GST No : 33ABCDE1234F1Z0` / `GST எண் : -`.
  static String line(String? value, {bool tamil = false}) =>
      '${tamil ? 'GST எண்' : 'GST No'} : ${display(value)}';

  /// Upper-case, all whitespace removed.
  static String normalize(String input) =>
      input.replaceAll(RegExp(r'\s+'), '').toUpperCase();

  /// The check character the first 14 characters of [n] must be followed by (null when they are not all letters / digits).
  static String? checkCharOf(String n) {
    if (n.length < 14) return null;
    var sum = 0;
    for (var i = 0; i < 14; i++) {
      final v = _chars.indexOf(n[i]);
      if (v < 0) return null;
      final p = v * (i.isEven ? 1 : 2);
      sum += p ~/ 36 + p % 36;
    }
    return _chars[(36 - sum % 36) % 36];
  }

  /// State name of a normalized number (null when its code is unknown).
  static String? stateOf(String n) => n.length < 2 ? null : states[n.substring(0, 2)];

  /// True when [input] is empty (optional) or a complete, valid GSTIN: right format, known state, correct check character.
  static bool isAcceptable(String input) => error(input) == null;

  /// Error text for the form, worked out as the person types (null = fine, including empty).
  static String? error(String input) {
    final n = normalize(input);
    if (n.isEmpty) return null;
    if (!_format.hasMatch(n)) return 'Enter a 15-character GST number';
    if (stateOf(n) == null) return 'Invalid GST number: unknown state code';
    if (checkCharOf(n) != n[14]) return 'Invalid GST number: a character is wrong (check character does not match)';
    return null;
  }
}
