// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Tamil (`ta`).
class AppLocalizationsTa extends AppLocalizations {
  AppLocalizationsTa([String locale = 'ta']) : super(locale);

  @override
  String get appTitle => 'அடின் ரெக்கி';

  @override
  String get langSwitchTooltip => 'மொழியை மாற்றவும் (ஆங்கிலம் / தமிழ்)';

  @override
  String get langBadge => 'அ';

  @override
  String get navHome => 'முகப்பு';

  @override
  String get navProjects => 'திட்டங்கள்';

  @override
  String get navSubmitted => 'சமர்ப்பிப்பு';

  @override
  String get navApprovals => 'ஒப்புதல்கள்';

  @override
  String get navActivity => 'செயல்பாடு';

  @override
  String get navProfile => 'சுயவிவரம்';

  @override
  String get projectsTitle => 'திட்டங்கள்';

  @override
  String get searchProjects => 'திட்டம், குறியீடு அல்லது பகுதியைத் தேடுக';

  @override
  String get yes => 'ஆம்';

  @override
  String get no => 'இல்லை';

  @override
  String get notApplicable => 'பொருந்தாது';

  @override
  String get next => 'அடுத்து';

  @override
  String get back => 'பின்னால்';

  @override
  String get done => 'முடிந்தது';

  @override
  String get save => 'சேமிக்கவும்';

  @override
  String get cancel => 'ரத்து செய்';

  @override
  String get remove => 'நீக்கு';

  @override
  String get skip => 'தவிர்';

  @override
  String get continueLabel => 'தொடரவும்';

  @override
  String get stepMediaType => 'மீடியா வகை';

  @override
  String get stepBoardDetails => 'பலகை விவரங்கள்';

  @override
  String get stepInstallationType => 'பொருத்தும் வகை';

  @override
  String get stepSiteQuestions => 'தளக் கேள்விகள்';

  @override
  String get stepSitePhotos => 'தளப் புகைப்படங்கள் மற்றும் குறியீடுகள்';

  @override
  String get stepVoiceNotes => 'குரல் மற்றும் எழுத்துக் குறிப்புகள்';

  @override
  String get stepDrawing => '2D வரைபடம் மற்றும் 3D முன்னோட்டம்';

  @override
  String get addMediaType => 'மீடியா வகையைச் சேர்க்கவும்';

  @override
  String get otherMedia => '+ பிற மீடியா வகை';

  @override
  String get otherInstallation => '+ பிற பொருத்தும் வகை';

  @override
  String get otherMediaTitle => 'பிற மீடியா வகை';

  @override
  String get otherMediaHint => 'மீடியா வகை அல்லது விளக்கத்தை உள்ளிடவும்';

  @override
  String get otherInstallationTitle => 'பிற பொருத்தும் வகை';

  @override
  String get otherInstallationHint => 'பொருத்தும் முறையை விவரிக்கவும்';

  @override
  String get recordVoice => 'குரல் பதிவு';

  @override
  String get stopRecording => 'பதிவை நிறுத்து';

  @override
  String get playRecording => 'இயக்கு';

  @override
  String get reRecord => 'மீண்டும் பதிவு செய்';

  @override
  String get textOrVoiceRequired =>
      'விளக்கத்தை எழுதவும் அல்லது குரல் பதிவு செய்யவும்.';

  @override
  String get techSpecRequired => 'தொழில்நுட்ப விவரக்குறிப்பு தேவை';

  @override
  String get removeMediaTitle => 'மீடியா வகையை நீக்கவா?';

  @override
  String get removeMediaTooltip => 'மீடியா வகையை நீக்கு';

  @override
  String get installationMeasurements => 'பொருத்தும் அளவீடுகள்';

  @override
  String get installationSafety => 'பொருத்தும் பாதுகாப்பு';

  @override
  String get additionalSiteRemarks => 'கூடுதல் தளக் குறிப்புகள்';

  @override
  String get commonSiteQuestions => 'பொதுவான தளக் கேள்விகள்';

  @override
  String get mediaSpecificQuestions => 'மீடியா சார்ந்த கேள்விகள்';

  @override
  String get installationSpecificQuestions =>
      'பொருத்தும் வகை சார்ந்த கேள்விகள்';

  @override
  String get gstLabel => 'GST எண் (விருப்பம்)';

  @override
  String get siteDetailsSummary => 'தள விவரச் சுருக்கம்';

  @override
  String get placementOptional => 'வைக்கும் இடம் (விருப்பம்)';

  @override
  String get boardNotesOptional => 'இந்தப் பலகைக்கான குறிப்புகள் (விருப்பம்)';

  @override
  String get boardReady => 'பலகை சமர்ப்பிக்கத் தயார்';

  @override
  String pendingItems(int count) {
    return '$count பணிகள் நிலுவையில் – பார்க்கத் தட்டவும்';
  }

  @override
  String requiredPending(int count) {
    return '$count கட்டாயக் கேள்விகள் நிலுவையில்';
  }

  @override
  String get capturePhotos =>
      'குறைந்தது ஒரு செல்லுபடியாகும் தளப் புகைப்படத்தை எடுக்கவும்.';

  @override
  String get markSignage =>
      'குறைந்தது ஒரு புகைப்படத்தில் பலகை பொருத்தும் இடத்தைக் குறிக்கவும்';

  @override
  String get tourOpenPhoto =>
      'பலகை பொருத்த வேண்டிய இடத்தைக் குறிக்க புகைப்படத்தைத் திறக்கவும்.';

  @override
  String get tourOpen => 'திற';

  @override
  String get tourSignageTool =>
      'பலகை பொருத்தும் இடத்தைக் குறிக்க Signage கருவியைத் தேர்ந்தெடுக்கவும்.';

  @override
  String get tourMarkArea => 'பலகை பொருத்தப்படும் சரியான இடத்தைக் குறிக்கவும்.';

  @override
  String get tourSave => 'குறியீட்டைச் சேமிக்க Save-ஐத் தட்டவும்.';

  @override
  String get tourMarkRequired =>
      'தொடர்வதற்கு முன் சேமிக்கப்பட்ட பலகைக் குறியீடு தேவை.';

  @override
  String get reviewAndSubmit => 'மதிப்பாய்வு & சமர்ப்பி';

  @override
  String get pdfPreview => 'முன்னோட்டம்';

  @override
  String get pdfDownload => 'பதிவிறக்கம்';

  @override
  String get reportSiteDetails => 'தள விவரச் சுருக்கம்';

  @override
  String get reportGst => 'GST எண்';

  @override
  String get selectMediaFirst => 'முதலில் மீடியா வகையைத் தேர்ந்தெடுக்கவும்.';
}
