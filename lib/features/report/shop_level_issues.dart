import '../../data/models/models.dart';

/// Shop-level mandatory details, ONE rule for the Review & Submit screen ([AppController.shopIssues]) and the combined PDF
/// ([shopLevelBlockers]) so the two can never disagree.
///
/// A [live] shop (read from the server) differs from an offline one in two items:
///  * the shop contact number is never required: the server does not ask for it and the field app cannot save it (it comes from
///    the Site master, read only);
///  * the shop GPS is only missing when NO photo of the shop carries a fix (the server already enforces a usable fix on every photo).
List<String> shopLevelIssues(Shop s, {bool live = false}) => [
  if (s.name.trim().isEmpty) 'Shop name is missing',
  if (!live && s.phone.trim().isEmpty) 'Shop contact number is missing',
  if (s.address.trim().isEmpty) 'Shop address is missing',
  if (s.geo == null && !(live && _anyPhotoFix(s))) 'Capture the shop GPS location',
];

bool _anyPhotoFix(Shop s) => s.boards.any((b) => b.photos.any((p) => p.geo != null));
