import 'ta_catalog.dart';
import 'ta_ui.dart';

/// Tamil wording of the PDF report's fixed vocabulary (headings, labels,
/// header / footer, status). Pure Dart (usable inside the PDF isolate).
///
/// Only DISPLAY wording is translated. Anything not listed here (shop
/// names, board names, custom descriptions, remarks, free text, measured
/// values) returns null and is printed exactly as entered.
class TamilReport {
  TamilReport._();

  static const _vocab = <String, String>{
    // Headings / sections
    'Shop overview': 'கடை கண்ணோட்டம்',
    'Review information': 'மதிப்பாய்வு தகவல்',
    'Site Details Summary': 'தள விவரச் சுருக்கம்',
    'Open issues': 'தீர்வு காணாத சிக்கல்கள்',
    'Installation measurements': 'பொருத்தும் அளவீடுகள்',
    'Obstructions': 'தடைகள்',
    'Board placement markers': 'பலகை வைக்கும் இட குறியீடுகள்',
    'Outstanding review comments': 'நிலுவையில் உள்ள மதிப்பாய்வு கருத்துகள்',
    // Key labels
    'Project': 'திட்டம்',
    'Task': 'பணி',
    'Brand': 'பிராண்ட்',
    'Shop': 'கடை',
    'Shop address': 'கடை முகவரி',
    'Landmark': 'அடையாளம்',
    'GPS': 'GPS',
    'Recce person': 'ரெக்கி செய்பவர்',
    'Visit date': 'வருகை தேதி',
    'Report generated': 'அறிக்கை உருவாக்கியது',
    'Approval status': 'ஒப்புதல் நிலை',
    'Submission version': 'சமர்ப்பிப்பு பதிப்பு',
    'Report content from': 'அறிக்கை உள்ளடக்கம்',
    'Total media groups': 'மொத்த மீடியா குழுக்கள்',
    'Total signage units': 'மொத்த பலகைகள்',
    'Media group ID': 'மீடியா குழு அடையாளம்',
    'Media type': 'மீடியா வகை',
    'Installation (group)': 'பொருத்தும் வகை (குழு)',
    'Installation type': 'பொருத்தும் வகை',
    'Quantity': 'எண்ணிக்கை',
    'Unit number': 'பலகை எண்',
    'Width': 'அகலம்',
    'Height': 'உயரம்',
    'Specification': 'விவரக்குறிப்பு',
    'Placement': 'வைக்கும் இடம்',
    'Site feasibility': 'தள சாத்தியக்கூறு',
    'GST No.': 'GST எண்',
    'Additional site remarks': 'கூடுதல் தளக் குறிப்புகள்',
    'Group notes': 'குழு குறிப்புகள்',
    'Media summary': 'மீடியா சுருக்கம்',
    'Media types': 'மீடியா வகைகள்',
    'Overall recce completion': 'ஒட்டுமொத்த ரெக்கி நிறைவு',
    'Open recce issues': 'தீர்வு காணாத ரெக்கி சிக்கல்கள்',
    'Site feasibility summary': 'தள சாத்தியக்கூறு சுருக்கம்',
    'Quantity context': 'எண்ணிக்கைச் சூழல்',
    'Ground clearance (bottom height)': 'தரை இடைவெளி (கீழ் உயரம்)',
    'Top height from ground': 'தரையிலிருந்து மேல் உயரம்',
    'Question': 'கேள்வி',
    'Response': 'பதில்',
    'Remarks': 'குறிப்புகள்',
    'Signage unit': 'பலகை',
    'Indicator': 'குறியீடு',
    'Reason': 'காரணம்',
    'Requires Review': 'மறுஆய்வு தேவை',
    'No Known Obstruction': 'அறியப்பட்ட தடை இல்லை',
    'Blocked / Needs Site Revision': 'தடை / தளத் திருத்தம் தேவை',
    // Values / status
    'Same size': 'ஒரே அளவு',
    'Different sizes': 'வெவ்வேறு அளவுகள்',
    'Yes': 'ஆம்',
    'No': 'இல்லை',
    'DRAFT': 'வரைவு',
    'APPROVED': 'ஒப்புதல்',
    'DRAFT - NOT APPROVED FOR FABRICATION':
        'வரைவு - தயாரிப்புக்கு ஒப்புதல் இல்லை',
    'ADINN SIGNAGE - SITE RECCE REPORT': 'அடின் சைனேஜ் - தள ரெக்கி அறிக்கை',
    'ADINN SIGNAGE – SITE RECCE REPORT': 'அடின் சைனேஜ் – தள ரெக்கி அறிக்கை',
    'DRAFT – NOT APPROVED FOR FABRICATION':
        'வரைவு – தயாரிப்புக்கு ஒப்புதல் அளிக்கப்படவில்லை',
    'Illustrative parametric model and schematic drawings from recorded measurements - not fabrication-certified.':
        'பதிவு செய்த அளவுகளிலிருந்து உருவாக்கிய விளக்கப் படங்கள் - தயாரிப்புச் சான்றிதழ் அல்ல.',
    'Page': 'பக்கம்',
    // Measurement sheet / cover wording.
    'Address': 'முகவரி',
    'Media': 'மீடியா',
    'Sidedness': 'பக்கங்கள்',
    'Installation': 'பொருத்துதல்',
    'Single-sided': 'ஒரு பக்கம்',
    'Double-sided': 'இரு பக்கம்',
    'Signage Item ID': 'பலகை அடையாளம்',
    'Pending': 'நிலுவையில்',
    'None': 'இல்லை',
    'Review comments': 'மதிப்பாய்வுக் கருத்துகள்',
    'Current draft (not yet submitted)':
        'தற்போதைய வரைவு (இன்னும் சமர்ப்பிக்கவில்லை)',
    'Recorded': 'பதிவு செய்தது',
    'Site answer': 'தள பதில்',
    'Not measured (illustrative)': 'அளக்கப்படவில்லை (விளக்கம்)',
    'Board width': 'பலகை அகலம்',
    'Board height': 'பலகை உயரம்',
    'Board depth': 'பலகை ஆழம்',
    'Mounting height (ground clearance)':
        'பொருத்தும் உயரம் (தரை இடைவெளி)',
    'Pole height above ground': 'தரைக்கு மேல் கம்ப உயரம்',
    'Pole embedment depth': 'கம்பம் புதைக்கும் ஆழம்',
    'Pole spacing': 'கம்ப இடைவெளி',
    'Pole count': 'கம்பங்களின் எண்ணிக்கை',
    'Support pipe count': 'தாங்கு குழாய் எண்ணிக்கை',
    'Support pipe length': 'தாங்கு குழாய் நீளம்',
    'Support pipe spacing': 'தாங்கு குழாய் இடைவெளி',
    'Frame thickness': 'சட்ட தடிமன்',
    'Material thickness': 'பொருள் தடிமன்',
    'Standoff offset': 'சுவரிலிருந்து நீட்சி',
    'Letter projection (front)': 'எழுத்து நீட்சி (முன்)',
    'Letter projection (rear)': 'எழுத்து நீட்சி (பின்)',
    'MDF thickness': 'MDF தடிமன்',
    'GSB panel width': 'GSB பேனல் அகலம்',
    'GSB panel height': 'GSB பேனல் உயரம்',
    'GSB box depth': 'GSB பெட்டி ஆழம்',
    'Opening angle': 'திறக்கும் கோணம்',
    'Rooftop frame height': 'மேற்கூரை சட்ட உயரம்',
    'Base width': 'அடித்தள அகலம்',
    'Base depth': 'அடித்தள ஆழம்',
    'Overall height': 'மொத்த உயரம்',
    'Measurements, checklist answers and electrical / obstruction '
            'details are as recorded on site by recce staff. This report is '
            'not a structural, electrical or municipal compliance '
            'certification. Before / Proposed images are visual proposals, '
            'not as-built photographs.':
        'அளவீடுகள், சரிபார்ப்புப் பட்டியல் பதில்கள், மின்சார / தடை விவரங்கள் '
        'ஆகியவை ரெக்கி பணியாளர்களால் தளத்தில் பதிவு செய்யப்பட்டவை. இந்த அறிக்கை '
        'கட்டமைப்பு, மின்சாரம் அல்லது நகராட்சி இணக்கச் சான்றிதழ் அல்ல. '
        'முன் / முன்மொழியப்பட்ட படங்கள் காட்சி முன்மொழிவுகளே, '
        'கட்டி முடிக்கப்பட்ட நிலையின் புகைப்படங்கள் அல்ல.',
    'Picture limit reached: only the first pictures are included to '
            'keep the PDF small. All pictures remain in the app.':
        'பட வரம்பு எட்டப்பட்டது: PDF சிறியதாக இருக்க முதல் படங்கள் '
        'மட்டுமே சேர்க்கப்பட்டுள்ளன. அனைத்துப் படங்களும் செயலியில் உள்ளன.',
    'Draft - not approved for fabrication.':
        'வரைவு - தயாரிப்புக்கு ஒப்புதல் இல்லை.',
    // Remaining report captions / table headers.
    'Site feasibility by signage unit (operational indicator only)':
        'பலகை வாரியாக தள சாத்தியக்கூறு (செயல்பாட்டுக் குறியீடு மட்டும்)',
    'Group': 'குழு',
    'Dimension': 'அளவு',
    'Measurement': 'அளவீடு',
    'Value': 'மதிப்பு',
    'Source': 'மூலம்',
    'Ground clearance / pole position diagram (not to exact scale)':
        'தரை இடைவெளி / கம்ப நிலை வரைபடம் (சரியான அளவில் இல்லை)',
    'Electrical information (as recorded - not a safety certificate)':
        'மின்சாரத் தகவல் (பதிவு செய்தபடி - பாதுகாப்புச் சான்று அல்ல)',
    'Photo': 'புகைப்படம்',
    'Marker': 'குறி',
    'Notes': 'குறிப்புகள்',
    'Installation details': 'பொருத்தும் விவரங்கள்',
    'Current submission version': 'தற்போதைய சமர்ப்பிப்பு பதிப்பு',
    'Submitted': 'சமர்ப்பிக்கப்பட்டது',
    'Business review': 'வணிக மதிப்பாய்வு',
    'Operations review': 'செயல்பாட்டு மதிப்பாய்வு',
    'Vendor remarks': 'விற்பனையாளர் குறிப்புகள்',
    'Version': 'பதிப்பு',
    'Type': 'வகை',
    'Comment': 'கருத்து',
    'Status': 'நிலை',
    'Reviewer': 'மதிப்பாய்வாளர்',
    'Image not available on this device':
        'இந்தச் சாதனத்தில் படம் கிடைக்கவில்லை',
    'No outstanding review comments.':
        'நிலுவையில் உள்ள மதிப்பாய்வுக் கருத்துகள் இல்லை.',
    'Not Assessed': 'மதிப்பீடு செய்யப்படவில்லை',
    'Ground level': 'தரை நிலை',
    'Not Started': 'தொடங்கவில்லை',
    'In Progress': 'நடைபெறுகிறது',
    'Completed': 'நிறைவடைந்தது',
    'Rejected': 'நிராகரிக்கப்பட்டது',
    'Pending Approval': 'ஒப்புதல் நிலுவையில் உள்ளது',
    'Open': 'திறந்தது',
    'Addressed': 'தீர்க்கப்பட்டது',
    'Verified': 'சரிபார்க்கப்பட்டது',
    'Draft': 'வரைவு',
    'High': 'அதிகம்',
    'Medium': 'நடுத்தரம்',
    'Low': 'குறைவு',
    'ADINN SIGNAGE': 'அடின் சைனேஜ்',
    '2D front elevation': '2D முன்புறத் தோற்றம்',
    '2D side elevation': '2D பக்கத் தோற்றம்',
    '3D opposite-side view': '3D எதிர்ப்பக்கத் தோற்றம்',
    '3D model - Illustrative Model': '3D மாதிரி - விளக்க மாதிரி',
  };

  static const _status = <String, String>{
    'Not Started': 'தொடங்கவில்லை',
    'In Progress': 'நடைபெறுகிறது',
    'Approved': 'ஒப்புதல்',
  };

  /// Fixed status/severity values that are safe to translate in table cells.
  static const fixedStatuses = <String>{
    'Not Started',
    'In Progress',
    'Completed',
    'Approved',
    'Rejected',
    'Pending Approval',
    'Requires Review',
    'Not Assessed',
    'Submitted',
    'Open',
    'Addressed',
    'Verified',
    'Draft',
    'High',
    'Medium',
    'Low',
  };

  static bool isFixedStatus(String value) =>
      fixedStatuses.contains(value.trim());

  /// Tamil wording for [en], or null when it must stay as written.
  static String? tr(String en) {
    final t = en.trim();
    final direct =
        _vocab[t] ??
        _vocab[t.toUpperCase()] ??
        TaCatalog.questions[t] ??
        TaCatalog.options[t] ??
        TaCatalog.media[t] ??
        TaCatalog.installations[t];
    if (direct != null) return direct;
    final pat = _pattern(t);
    if (pat != null) return pat;
    final grp = RegExp(
      r'^Media group: (.+) - (.+) \(qty (\d+)\)$',
    ).firstMatch(t);
    if (grp != null) {
      final media = TaCatalog.media[grp.group(2)!] ?? grp.group(2)!;
      return 'மீடியா குழு: ${grp.group(1)} - $media '
          '(எண்ணிக்கை ${grp.group(3)})';
    }
    final sheet = RegExp(r'^MEASUREMENT SHEET - (.+)$').firstMatch(t);
    if (sheet != null) {
      return 'அளவீட்டுத் தாள் - ${sheet.group(1)}';
    }
    final cur = RegExp(r'^Current status: (.+)$').firstMatch(t);
    if (cur != null) {
      return 'தற்போதைய நிலை: ${_status[cur.group(1)] ?? cur.group(1)}';
    }
    final pics = RegExp(r'^Photos and drawings - (.+)$').firstMatch(t);
    if (pics != null) {
      return 'புகைப்படங்கள் மற்றும் வரைபடங்கள் - ${pics.group(1)}';
    }
    // Per-photo meta line: the fixed words are translated, the time and the coordinates stay as printed.
    final gpsMeta = RegExp(
      r'^Captured (.+) \| Lat (.+), Long (.+?) \(±(.+) m\)$',
    ).firstMatch(t);
    if (gpsMeta != null) {
      return 'எடுத்த நேரம் ${gpsMeta.group(1)} | அட்சரேகை '
          '${gpsMeta.group(2)}, தீர்க்கரேகை ${gpsMeta.group(3)} '
          '(±${gpsMeta.group(4)} மீ)';
    }
    final noGpsMeta = RegExp(
      r'^Captured (.+) \| GPS: not available$',
    ).firstMatch(t);
    if (noGpsMeta != null) {
      return 'எடுத்த நேரம் ${noGpsMeta.group(1)} | GPS கிடைக்கவில்லை';
    }
    // Photo captions (data inside is user-entered and stays as written).
    // "Front view #2 — Original Photo (Unit 01)" / "Front view #2 — Drawing Photo: 2 marking(s)": the angle name is translated, the number stays.
    final named = RegExp(r'^(.+?)( #\d+)? — (Original Photo|Drawing Photo)(.*)$').firstMatch(t);
    if (named != null) {
      final angle = TaUi.tr(named.group(1)!) ?? named.group(1)!;
      final what = named.group(3) == 'Original Photo' ? 'அசல் புகைப்படம்' : 'வரைபடம் சேர்க்கப்பட்ட புகைப்படம்';
      return '$angle${named.group(2) ?? ''} — $what${named.group(4)}';
    }
    final orig = RegExp(r'^Original site photo [–-] (.+)$').firstMatch(t);
    if (orig != null) return 'அசல் தளப் புகைப்படம் – ${orig.group(1)}';
    final ann = RegExp(r'^Annotated site photo [–-] (.+)$').firstMatch(t);
    if (ann != null) return 'குறியிடப்பட்ட தளப் புகைப்படம் – ${ann.group(1)}';
    final annShort = RegExp(r'^Annotated [–-] (.+)$').firstMatch(t);
    if (annShort != null) return 'குறியிடப்பட்டது – ${annShort.group(1)}';
    if (t == 'whole media group') return 'முழு மீடியா குழு';
    if (t == 'electrical mapping') return 'மின்சார வரைபடம்';
    // Report footer / drawing dimension labels.
    final gen = RegExp(
      r'^Generated (.+) - Adinn Signage Recce \(offline\)\. ?(.*)$',
    ).firstMatch(t);
    if (gen != null) {
      final tail = gen.group(2)!.isEmpty
          ? ''
          : ' ${_vocab[gen.group(2)!.trim()] ?? gen.group(2)!}';
      return 'உருவாக்கப்பட்டது ${gen.group(1)} - அடின் சைனேஜ் ரெக்கி '
          '(ஆஃப்லைன்).$tail';
    }
    final dim = RegExp(
      r'^(W|H|Bottom|Top|Pole spacing|Embedment|Available wall|Overall) (.+)$',
    ).firstMatch(t);
    if (dim != null) {
      const names = {
        'W': 'அகலம்',
        'H': 'உயரம்',
        'Bottom': 'கீழ்',
        'Top': 'மேல்',
        'Pole spacing': 'கம்ப இடைவெளி',
        'Embedment': 'அடித்தள ஆழம்',
        'Available wall': 'கிடைக்கும் சுவர்',
        'Overall': 'மொத்தம்',
      };
      return '${names[dim.group(1)]} ${dim.group(2)}';
    }
    final clear = RegExp(r'^Clearances: (.+)$').firstMatch(t);
    if (clear != null) return 'இடைவெளிகள்: ${clear.group(1)}';
    final checklist = RegExp(r'^Site checklist - (.+)$').firstMatch(t);
    if (checklist != null)
      return 'தள சரிபார்ப்புப் பட்டியல் - ${checklist.group(1)}';
    final rej = RegExp(r'^Rejected v(.+) by (.+) (.+)$').firstMatch(t);
    if (rej != null)
      return 'v${rej.group(1)} ${rej.group(3)} ஆல் நிராகரிக்கப்பட்டது';
    final reasons = RegExp(r'^Reasons: (.+)$').firstMatch(t);
    if (reasons != null) return 'காரணங்கள்: ${reasons.group(1)}';
    final remarksFull = RegExp(r'^Remarks \(full\) - (.+)$').firstMatch(t);
    if (remarksFull != null)
      return 'குறிப்புகள் (முழு) - ${remarksFull.group(1)}';
    final marked = RegExp(r'^Marked on photos: (.+)$').firstMatch(t);
    if (marked != null)
      return 'புகைப்படங்களில் குறிக்கப்பட்டவை: ${marked.group(1)}';
    final perspective = RegExp(
      r'^Perspective placement drawn on: (.+)$',
    ).firstMatch(t);
    if (perspective != null) {
      return 'கோணப் பலகை இடம் வரையப்பட்டது: ${perspective.group(1)}';
    }
    final gen2 = RegExp(r'^Generated (.+)$').firstMatch(t);
    if (gen2 != null) return 'உருவாக்கப்பட்டது ${gen2.group(1)}';
    // Shared UI vocabulary (labels such as "Frame thickness").
    return TaUi.tr(t);
  }

  /// Generated fixed forms (counts / unit numbers); the numbers are kept.
  static String? _pattern(String t) {
    var m = RegExp(r'^(.+) - (\d+) Units?$').firstMatch(t);
    if (m != null) {
      return '${_direct(m.group(1)!) ?? m.group(1)} - ${m.group(2)} பலகை';
    }
    m = RegExp(r'^Unit (\d+)$').firstMatch(t);
    if (m != null) return 'பலகை ${m.group(1)}';
    m = RegExp(
      r'^Unit (\d+) of (\d+) [-–] (same size|individual size)$',
    ).firstMatch(t);
    if (m != null) {
      final kind = m.group(3) == 'same size' ? 'ஒரே அளவு' : 'தனி அளவு';
      return 'பலகை ${m.group(1)} / ${m.group(2)} - $kind';
    }
    m = RegExp(r'^(\d+) - (Same size|Different sizes)$').firstMatch(t);
    if (m != null) return '${m.group(1)} - ${_vocab[m.group(2)!]}';
    m = RegExp(
      r'^(\d+)% \((\d+) of (\d+) units with size and complete checklist\)$',
    ).firstMatch(t);
    if (m != null) {
      return '${m.group(1)}% (${m.group(3)} பலகைகளில் ${m.group(2)} '
          'அளவும் முழுமையான பட்டியலும்)';
    }
    m = RegExp(r'^Signage Item ID: (.+)$').firstMatch(t);
    if (m != null) return 'பலகை அடையாளம்: ${m.group(1)}';
    return null;
  }

  static String? _direct(String t) =>
      _vocab[t] ??
      TaCatalog.questions[t] ??
      TaCatalog.options[t] ??
      TaCatalog.media[t] ??
      TaCatalog.installations[t];

  /// Table / key-value CELL text that is the report's own wording (exact,
  /// case-sensitive match) - never user text.
  static bool isPredefined(String value) {
    final t = value.trim();
    if (t.isEmpty) return false;
    return _direct(t) != null || _pattern(t) != null;
  }
}
