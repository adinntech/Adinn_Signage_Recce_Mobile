/// Active vendor question policy — FINAL whitelist approved by the vendor.
///
/// Question DEFINITIONS are never deleted: this policy only decides which
/// questions are asked for new work. Stored answers, historical submissions,
/// reports and legacy media types are untouched.
class VendorQuestionPolicy {
  VendorQuestionPolicy._();

  /// Media types the policy applies to (the selectable media).
  static const mediaCodes = {
    'GSB',
    'NLB',
    'FOAM_VINYL',
    'ACRYLIC',
    'OWV',
    'PLAIN_VINYL',
    'MDF',
    'OTHER',
  };

  /// Four mandatory common Site Questions (order defined in the catalog).
  static const commonSite = {
    'existing_board',
    'remove_existing',
    'electricity_nearby',
    'access_method',
  };

  /// Only mandatory common checklist item. The former 11 feasibility-review
  /// questions and all red-crossed items are removed from active vendor input.
  /// Electricity is asked ONCE, as the Site Question `electricity_nearby`;
  /// the legacy checklist copy stays defined (history) but is not active.
  static const commonChecklist = {'checklist_remarks'};

  static bool appliesTo(String? mediaCode) => mediaCodes.contains(mediaCode);

  static bool _wallMount(String? installation) =>
      installation == 'wall_mount';

  static bool _glassPasting(String? installation) =>
      installation == 'glass_pasting';

  /// Site Question visibility for a media + installation combination.
  static bool siteActive(
    String? mediaCode,
    String id, {
    String? installationCode,
  }) {
    if (!appliesTo(mediaCode)) return true; // legacy media keep every question
    if (commonSite.contains(id)) return true;
    // Pole length (2026-12-31): asked for a single / double pole board only, as a Site Question.
    if (id == 'pole_length' && (installationCode == 'single_pole' || installationCode == 'double_pole')) return true;
    if (id == 'wall_type' &&
        (mediaCode == 'FOAM_VINYL' || mediaCode == 'ACRYLIC') &&
        _wallMount(installationCode)) {
      return true;
    }
    if (id == 'existing_stickers' &&
        mediaCode == 'OWV' &&
        _glassPasting(installationCode)) {
      return true;
    }
    return false;
  }

  /// Checklist visibility (electricity is a universal mandatory question).
  static bool checklistActive(
    String? mediaCode,
    String id, {
    String? installationCode,
  }) {
    if (!appliesTo(mediaCode)) return true;
    if (commonChecklist.contains(id)) return true;
    if (id == 'existing_stickers' &&
        mediaCode == 'OWV' &&
        _glassPasting(installationCode)) {
      return true;
    }
    return false;
  }

  // Kept as explicit empty sets so old call sites that still reference the
  // previous geometry-only / safety groupings remain source-compatible.
  /// Geometry-only inputs shown as Installation Measurements, not questions.
  static const measurementIds = {
    'mount_height',
    'pole_height',
    'pole_gap',
    'foundation_depth',
    'structure_height',
    'building_floors',
    'projection',
  };

  static const Set<String> retainedSite = {};
  static const Set<String> reviewRetainedSite = {};
  static const Set<String> retainedChecklist = {};
  static const Set<String> reviewRetainedChecklist = {};
  static const Set<String> safetyIds = {};

  static bool isMeasurement(String? mediaCode, String id) =>
      appliesTo(mediaCode) && measurementIds.contains(id);
  static bool isSafety(String? mediaCode, String id) => false;
}
