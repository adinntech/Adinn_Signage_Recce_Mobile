import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/input_formats.dart';
import '../../data/catalog/question_equivalence.dart';
import '../../data/catalog/signage_catalog.dart';
import '../../data/catalog/site_checklists.dart';
import '../../data/models/models.dart';
import '../../data/models/photo_requirement.dart';
import '../../data/models/installation_poles.dart';
import '../../state/app_controller.dart';
import '../../state/live_link.dart' show shopOverviewPending, shopOverviewRequiredIssue;
import '../live_recce/data/recce_models.dart' show CorrectionProgress, CorrectionTarget;
import '../gsb/gsb_board.dart';
import '../gsb/gsb_rules.dart';
import '../gsb/gsb_type_sheet.dart';
import '../nlb/nlb_rules.dart';
import '../nlb/nlb_type_sheet.dart';
import '../notes/voice_notes_section.dart';
import '../photos/photo_section.dart';
import '../ar/camera_ar_screen.dart';
import '../preview_live/preview_gallery.dart';
import 'media_type_grid.dart';
import '../survey/checklist_form.dart';
import 'installation_choice_card.dart';
import 'installation_pole_summary.dart';
import 'board_picker.dart';
import 'installation_modes.dart';
import '../shop/add_media_sheet.dart';
import '../../data/catalog/vendor_question_policy.dart';
import '../../core/widgets/language_switcher.dart';
import '../../l10n/l10n.dart';
import '../notes/other_spec_dialog.dart';
import 'gst_field.dart';
import 'sales_manager_section.dart';
import '../live_recce/data/live_services.dart';
import '../live_recce/data/sales_manager_controller.dart';
import 'media_tabs.dart';
import 'quantity_size_section.dart';
import 'site_questions_form.dart';

/// Display-only helpers: generated names get a Tamil prefix, custom names
/// are never touched.
String _unitNameL(BuildContext context, Board b, SignageUnit u) {
  final n = SignageCatalog.unitName(b, u);
  return SignageCatalog.isAutoBoardName(n) ? context.generatedBoardName(n) : n;
}

String _boardNameL(BuildContext context, Board b) =>
    SignageCatalog.isAutoBoardName(b.name)
    ? context.generatedBoardName(b.name)
    : b.name;

String _installationSummaryL(BuildContext context, Board b) {
  const empty = 'Installation not set';
  if (!context.isTamil) {
    return SignageCatalog.installationSummary(b, empty: empty);
  }
  if (SignageCatalog.hasMixedInstallations(b)) {
    final names = <String>[
      for (final u in b.activeUnits)
        context.installationLabel(
          SignageCatalog.installationNameOf(b, u, empty: empty),
        ),
    ].toSet().toList();
    return context.uf('Mixed ({0})', [names.join(' / ')]);
  }
  return context.installationLabel(
    SignageCatalog.installation(SignageCatalog.primaryInstallation(b))?.name ??
        empty,
  );
}

/// Step-by-step capture of one signage board:
/// board details → media → installation → site questions → photos → notes →
/// drawings. Every change is saved locally immediately.
class BoardEditorScreen extends StatefulWidget {
  const BoardEditorScreen({
    super.key,
    required this.shopId,
    required this.boardId,
    this.initialStep,
    this.initialUnitId,
    this.initialPhotoId,
  });

  final String shopId;
  final String boardId;

  /// A flagged (rework) photo to scroll to, highlight and explain (by its stable id). Null = none.
  final String? initialPhotoId;

  /// Physical board to open (e.g. from a pending issue). Null = last used
  /// / first board.
  final String? initialUnitId;

  /// Step to open (e.g. 0 = Board Details from the Camera AR dimension
  /// panel). Null = first incomplete step (default behaviour).
  final int? initialStep;

  /// Media Type is the first step (usually already chosen in the Add Media
  /// Type popup).
  static const mediaTypeStep = 0;

  /// Board name, quantity and measurements are the second step.
  static const boardDetailsStep = 1;

  static const installationStep = 2;

  static const siteQuestionsStep = 3;

  /// Optional sales manager details (name, email, phone, visiting card): never a readiness item.
  static const salesManagerStep = 4;

  static const photosStep = 5;
  static const notesStep = 6;
  static const drawingStep = 7;

  /// Editor step that resolves an issue of [section].
  static int stepFor(IssueSection section) => switch (section) {
    IssueSection.media => mediaTypeStep,
    IssueSection.details => boardDetailsStep,
    IssueSection.installation => installationStep,
    IssueSection.questions => siteQuestionsStep,
    IssueSection.photos => photosStep,
  };

  /// Legacy name kept for callers: there is no separate measurements step
  /// any more, it is part of Board Details.
  static const measurementsStep = boardDetailsStep;

  static const stepCount = 8;

  /// The step a media type opens at right after "+ Add Media Type" created [created] (2026-12-31): Board Details, expanded, for every
  /// user (vendor and in-house). A step remembered for an earlier board with the same id is forgotten, so a new media type never
  /// opens at Site Photos. A group that still has no media type opens at Media Type. Nothing is saved or skipped here.
  static int afterAddMediaStep(AppController c, List<Board> created) {
    for (final b in created) {
      c.editorStep.remove(b.id);
    }
    return created.firstOrNull?.mediaCode == null ? mediaTypeStep : boardDetailsStep;
  }

  @override
  State<BoardEditorScreen> createState() => _BoardEditorScreenState();
}

class _BoardEditorScreenState extends State<BoardEditorScreen> {
  int _step = 0;

  /// Tapping the active section heading again collapses its body. The valid
  /// workflow step stays in [_step] so Next/Back/issue navigation are intact.
  /// Collapsed is tied to the step it was collapsed on, so any programmatic
  /// jump to another step (issue links, media / board switching, drawing
  /// shortcuts) always shows the new step expanded - never a stale empty body.
  /// Presentation only: no form data is touched.
  int? _collapsedStep;
  bool get _sectionCollapsed => _collapsedStep == _step;
  set _sectionCollapsed(bool v) => _collapsedStep = v ? _step : null;

  /// null = derive from the data (mixed installations => different).
  bool? _diffInstall;

  /// Bumped after "Copy Common Answers" so the questions form rebuilds.
  int _copyTick = 0;

  late final AppController _ctl;
  bool _switching = false;

  /// Auto-fill of common answers runs at most once per physical board per
  /// editor session (never re-applied on rebuilds).
  final Set<String> _autoFillTried = {};
  final Map<String, Set<String>> _autoFilled = {};
  final Map<String, String> _autoFillNote = {};

  /// Physical board (unit) currently edited in Site Questions / previews.
  String? _unitId;
  bool _savingDraft = false;
  final _name = TextEditingController();
  final _w = TextEditingController();
  final _h = TextEditingController();
  final _note = TextEditingController();

  SalesManagerController? _sales;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    SalesManagerController? next;
    try {
      next = context.read<LiveServices>().salesManagers.of(widget.shopId);
    } catch (_) {
      next = null; // offline demo / tests without live services
    }
    if (identical(next, _sales)) return;
    _sales?.removeListener(_salesChanged);
    _sales = next;
    next?.addListener(_salesChanged);
  }

  void _salesChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _ctl = context.read<AppController>();
    final b = _ctl.board(widget.shopId, widget.boardId);
    if (b != null) {
      _name.text = b.name;
      _syncSize(b);
      _note.text = b.textNote;
      // Jump to the requested step, else the first incomplete one.
      // Requested step, else where this board was left (media tab switch),
      // else the first incomplete step.
      _step =
          (widget.initialStep ?? _ctl.editorStep[b.id] ?? _firstIncomplete(b))
              .clamp(0, BoardEditorScreen.stepCount - 1);
      _unitId =
          b.unitById(widget.initialUnitId)?.id ??
          b.unitById(_ctl.editorUnit[b.id])?.id;
      _openReworkSection(b);
    }
  }

  /// A media group with an open server correction opens straight at what the reviewer asked for (derived from the server's correction
  /// targets, never from a label): Board Details when a measurement is named, else the replacement photo. An explicit target (a tapped
  /// notification / photo) is kept. Normal recce boards are untouched.
  void _openReworkSection(Board b) {
    if (widget.initialStep != null || widget.initialPhotoId != null) return;
    final mine = [for (final t in _ctl.correctionTargetsOf(widget.shopId)) if (t.mediaKey == b.id) t];
    if (mine.isEmpty) return;
    final first = mine.firstWhere((t) => t.isMeasurement, orElse: () => mine.first);
    _unitId = b.unitById(first.unitKey)?.id ?? _unitId;
    _step = first.isMeasurement ? BoardEditorScreen.boardDetailsStep : BoardEditorScreen.photosStep;
  }

  /// Physical boards of [b] that carry a photo the reviewers flagged (by the photo's stable id; a photo not linked to one board
  /// flags none of them, only the media group).
  Set<String> _flaggedUnits(AppController c, Board b) {
    // Boards with an open server correction (photo and / or measurement), by their stable unit key; never by position.
    final fix = {for (final t in c.correctionTargetsOf(widget.shopId)) if (t.mediaKey == b.id) t.unitKey};
    final flags = c.reworkFlagsOf(widget.shopId);
    if (!flags.boardFlagged(b.id)) return fix;
    return {
      ...fix,
      for (final p in b.photos)
        if (flags.photo(p.id) != null) ...p.unitIds,
    };
  }

  /// Selected physical board of [b] (falls back to the first one).
  SignageUnit? _unit(Board b) =>
      b.activeUnits.where((u) => u.id == _unitId).firstOrNull ??
      SignageCatalog.firstUnit(b);

  void _selectUnit(Board b, SignageUnit u) {
    setState(() => _unitId = u.id);
    _ctl.editorUnit[b.id] = u.id;
  }

  /// Opens the section (and board) that resolves a blocking issue.
  void _goToIssue(Board b, BoardIssue i) {
    final u = b.unitById(i.unitId);
    setState(() {
      if (u != null) _unitId = u.id;
      _step = BoardEditorScreen.stepFor(i.section);
      _sectionCollapsed = false;
    });
  }

  void _syncSize(Board b) {
    _w.text = b.width == null ? '' : fmtNum(b.width!);
    _h.text = b.height == null ? '' : fmtNum(b.height!);
  }

  /// Media tab tap: offers "Save as Draft?" when this board is incomplete
  /// and changed since its last draft save; stays here if saving fails.
  Future<void> _switchTo(Shop shop, Board cur, Board other) async {
    if (_switching || other.id == cur.id) return;
    _switching = true;
    try {
      if (_ctl.canEdit(shop) && _ctl.needsDraftPrompt(cur)) {
        final save = await showSaveDraftDialog(
          context,
          from: mediaTabLabel(cur, shop.boards),
          to: mediaTabLabel(other, shop.boards),
        );
        if (!save || !mounted) return;
        final ok = await _ctl.saveDraft(widget.shopId, cur);
        if (!mounted) return;
        if (!ok) {
          showSnack(
            context,
            context.uf(
              'Draft could not be saved on this device. Nothing was lost – '
              'you are still on {0}.',
              [cur.name],
            ),
            error: true,
          );
          return;
        }
      }
      _ctl.editorStep[cur.id] = _step;
      await Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) =>
              BoardEditorScreen(shopId: widget.shopId, boardId: other.id),
          transitionDuration: Duration.zero,
        ),
      );
    } finally {
      _switching = false;
    }
  }

  bool _addingMedia = false;
  bool _removing = false;

  /// Removes ONLY the selected media group (its physical boards, photos,
  /// measurements, markings and draft) after confirmation. Other media
  /// groups are untouched; photos still referenced by submitted versions keep
  /// their file. Afterwards the nearest remaining media opens (or Shop
  /// Details when none is left).
  Future<void> _removeMedia(Shop shop, Board cur) async {
    if (_removing || _switching || _addingMedia || !_ctl.canEdit(shop)) return;
    _removing = true;
    try {
      final idx = shop.boards.indexWhere((b) => b.id == cur.id);
      final ok = await confirmDialog(
        context,
        title: context.t.removeMediaTitle,
        message:
            '${mediaTabLabel(cur, shop.boards)} will be removed.\n'
            'Physical boards: ${cur.activeUnits.length}\n'
            'Photos: ${cur.photos.length} • Markings: ${cur.annotationCount}\n'
            'Voice notes: ${cur.voiceNotes.length}\n'
            'Its measurements, photos, markings and draft answers are '
            'removed. Other media types are not affected; earlier submitted '
            'versions keep their own copy.',
        confirmText: 'Remove',
        destructive: true,
      );
      if (!ok || !mounted) return;
      await _ctl.deleteBoard(widget.shopId, cur.id);
      if (!mounted) return;
      final rest = _ctl.shop(widget.shopId)?.boards ?? const <Board>[];
      if (rest.isEmpty) {
        Navigator.of(context).pop();
        return;
      }
      final next = rest[(idx - 1).clamp(0, rest.length - 1)];
      await Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) =>
              BoardEditorScreen(shopId: widget.shopId, boardId: next.id),
          transitionDuration: Duration.zero,
        ),
      );
    } finally {
      _removing = false;
    }
  }

  /// "+" beside the media tabs: same add-media flow as Shop Details. An
  /// incomplete, changed board is saved as a draft first; the new media opens
  /// afterwards. Rapid taps never create twice.
  Future<void> _addMedia(Shop shop, Board cur) async {
    if (_addingMedia || _switching) return;
    _addingMedia = true;
    try {
      if (_ctl.needsDraftPrompt(cur)) {
        final save = await showSaveDraftDialog(
          context,
          from: mediaTabLabel(cur, shop.boards),
          to: 'the new media',
        );
        if (!save || !mounted) return;
        if (!await _ctl.saveDraft(widget.shopId, cur)) {
          if (mounted) {
            showSnack(
              context,
              context.ui(
                'Draft could not be saved on this device. Nothing was lost.',
              ),
              error: true,
            );
          }
          return;
        }
      }
      if (!mounted) return;
      final created = await runAddMedia(context, _ctl, widget.shopId);
      if (created.isEmpty || !mounted) return;
      _ctl.editorStep[cur.id] = _step;
      await Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          pageBuilder: (_, _, _) => BoardEditorScreen(
            shopId: widget.shopId,
            boardId: created.first.id,
            // A new media type always opens at Board Details (never a step remembered for an earlier board with the same id).
            initialStep: BoardEditorScreen.afterAddMediaStep(_ctl, created),
          ),
          transitionDuration: Duration.zero,
        ),
      );
    } finally {
      _addingMedia = false;
    }
  }

  /// Carries compatible common answers from another physical board of this
  /// shop into unanswered fields of board [u], once per board. Conflicting
  /// sources are never auto-picked.
  void _maybeAutoFill(Shop shop, Board b, SignageUnit u) {
    if (!_autoFillTried.add(u.id)) return;
    if (!_ctl.canEdit(shop) || b.installationOf(u) == null) return;
    final r = SignageCatalog.autoFillSourceForUnit(b, u, shop.boards);
    if (r.conflicting.isNotEmpty) {
      _autoFillNote[u.id] =
          'Common answers differ between '
          '${r.conflicting.map((e) => SignageCatalog.unitName(e.$1, e.$2)).join(', ')}'
          '. Use Copy Common Answers to choose the source.';
      return;
    }
    final sb = r.board, su = r.unit;
    if (sb == null || su == null) return;
    final ids = SignageCatalog.planUnitAnswers(
      sb,
      su,
      b,
      u,
    ).toCopy.map((q) => q.id).toSet();
    final n = _ctl.copyCommonAnswers(
      widget.shopId,
      sb,
      b,
      sourceUnit: su,
      targetUnit: u,
    );
    if (n > 0) {
      _autoFilled[u.id] = ids;
      _autoFillNote[u.id] =
          'Common answers carried from ${SignageCatalog.unitName(sb, su)}. '
          'You can update them if needed.';
      _copyTick++;
    }
  }

  Future<void> _saveDraftNow(Board b) async {
    if (_savingDraft) return;
    _savingDraft = true;
    final ok = await _ctl.saveDraft(widget.shopId, b);
    _savingDraft = false;
    if (!mounted) return;
    setState(() {});
    showSnack(
      context,
      ok
          ? 'Draft saved on this device.'
          : 'Draft could not be saved on this device. Tap again to retry.',
      error: !ok,
    );
  }

  @override
  void dispose() {
    _ctl.editorStep[widget.boardId] = _step;
    if (_unitId != null) _ctl.editorUnit[widget.boardId] = _unitId!;
    _name.dispose();
    _w.dispose();
    _h.dispose();
    _note.dispose();
    _sales?.removeListener(_salesChanged);
    super.dispose();
  }

  bool _mediaDone(Board b) => SignageCatalog.media(b.mediaCode) != null;
  bool _installDone(Board b) =>
      _mediaDone(b) && SignageCatalog.installationComplete(b);

  /// Site Questions AND the physical-board checklist of every board: the
  /// same rules as [AppController.boardIssues].
  bool _questionsDone(Board b) =>
      _installDone(b) && _ctl.siteQuestionsPending(b) == 0;

  bool _detailsDone(Board b) => b.name.trim().isNotEmpty && b.hasSize;

  bool _badDimension(double? v) => v != null && (!v.isFinite || v <= 0);

  /// Shows the validation state on Board Details when a typed dimension is
  /// invalid, even though the basic size is not complete yet.
  bool _detailsInvalid(Board b) {
    if (_badDimension(b.width) || _badDimension(b.height)) return true;
    if (b.isSameSize) return false;
    for (final u in b.activeUnits) {
      if (_badDimension(u.width) || _badDimension(u.height)) return true;
    }
    return false;
  }

  String _detailsSummary(Board b) {
    final count = '${b.quantity} ${b.quantity == 1 ? 'Board' : 'Boards'}';
    if (!b.hasSize) return '$count · measurements pending';
    if (!b.isSameSize) {
      return '$count · different sizes · ${fmtNum(b.areaSqFt)} sq ft';
    }
    return '$count · ${fmtSize(b.width, b.height, b.unit)}'
        '${b.quantity > 1 ? ' ×${b.quantity}' : ''}'
        ' · ${fmtNum(b.areaSqFt)} sq ft';
  }

  int _firstIncomplete(Board b) {
    if (!_mediaDone(b)) return BoardEditorScreen.mediaTypeStep;
    if (!_detailsDone(b)) return BoardEditorScreen.boardDetailsStep;
    if (!_installDone(b)) return BoardEditorScreen.installationStep;
    if (!_questionsDone(b)) return BoardEditorScreen.siteQuestionsStep;
    if (b.photos.isEmpty) return BoardEditorScreen.photosStep;
    return 0;
  }

  /// Answers that no longer apply move to [Board.answersArchive] (never
  /// silently lost); archived answers that apply again are restored.
  int _pruneAnswers(Board b) {
    // [Board.answers] belongs to the first physical board: prune it for
    // that board's own installation.
    final first = SignageCatalog.firstUnit(b);
    final ids = SignageCatalog.questionsFor(
      b.mediaCode,
      first == null
          ? SignageCatalog.primaryInstallation(b)
          : b.installationOf(first),
    ).map((q) => q.id).toSet();
    final moved = <String>[];
    b.answers.removeWhere((k, v) {
      if (ids.contains(k)) return false;
      b.answersArchive[k] = v;
      moved.add(k);
      return true;
    });
    for (final k in ids) {
      if (!b.answers.containsKey(k) && b.answersArchive.containsKey(k)) {
        b.answers[k] = b.answersArchive.remove(k);
      }
    }
    return moved.length;
  }

  void _notePruned(int n) {
    if (n == 0 || !mounted) return;
    showSnack(
      context,
      '$n answer${n == 1 ? '' : 's'} no longer apply – kept aside and '
      'restored if you switch back.',
    );
  }

  /// After media / subtype is chosen: Board Details next unless it is
  /// already complete, then Installation Type. Also refreshes the (possibly
  /// auto-renamed) board name field.
  void _afterMediaChosen(Board b) {
    _name.text = b.name;
    setState(
      () => _step = _detailsDone(b)
          ? BoardEditorScreen.installationStep
          : BoardEditorScreen.boardDetailsStep,
    );
  }

  /// The Add-Media option key a board stands for (exact subtype identity).
  static String _optionKey(Board o) => o.mediaCode == SignageCatalog.gsb
      ? (o.doubleSided == true ? 'GSB_DOUBLE' : 'GSB_SINGLE')
      : o.mediaCode == SignageCatalog.nlb
      ? SignageCatalog.nlbKeyOf(o)
      : (o.mediaCode ?? '');

  /// Changing the media type of an existing group: refuses an exact subtype the shop already has (never merged or overwritten) and
  /// asks before dropping settings that depend on the old type. False = nothing changes.
  Future<bool> _okToChange(
    AppController c,
    Board b,
    String newCode,
    String newKey,
  ) async {
    final shop = c.shop(widget.shopId);
    if (newCode != SignageCatalog.otherMedia &&
        (shop?.boards.any((o) => o.id != b.id && _optionKey(o) == newKey) ??
            false)) {
      showSnack(
        context,
        context.ui(
          'This media type is already in the shop. Edit its quantity '
          'instead; groups are never merged.',
        ),
        error: true,
      );
      return false;
    }
    if (b.mediaCode == null || b.mediaCode == newCode) return true;
    final hasData = b.photos.isNotEmpty ||
        b.answers.isNotEmpty ||
        (b.width ?? 0) > 0 ||
        b.activeUnits.any((u) => u.installationCode != null);
    if (!hasData) return true;
    final ok = await confirmDialog(
      context,
      title: context.ui('Change media type?'),
      message: context.ui(
        'Photos, measurements and compatible answers are kept. The '
        'installation, site questions, 2D / 3D drawing and markings of the '
        'old type may need to be reviewed or selected again.',
      ),
      confirmText: context.ui('Change'),
    );
    return ok && mounted;
  }

  /// Media card tap. GSB first asks for the board type (single / double);
  /// cancelling the sheet leaves the recce untouched. Other media are
  /// selected directly, exactly as before.
  Future<void> _onMediaTap(AppController c, Board b, MediaType m) async {
    if (m.code == SignageCatalog.otherMedia) {
      // Description first; cancel leaves the recce untouched.
      final spec = await showOtherSpecDialog(
        context,
        title: context.t.otherMediaTitle,
        hint: context.t.otherMediaHint,
        initial: b.mediaCode == m.code ? b.customMedia : null,
      );
      if (spec == null || !mounted) return;
      if (!await _okToChange(c, b, m.code, m.code)) return;
      b.customMedia = spec;
      _selectMedia(c, b, m);
      return;
    }
    if (m.code == SignageCatalog.nlb) {
      await _onNlbTap(c, b, m);
      return;
    }
    if (m.code != SignageCatalog.gsb) {
      if (!await _okToChange(c, b, m.code, m.code)) return;
      _selectMedia(c, b, m);
      return;
    }
    // Restore only an explicit, saved GSB choice (never carry over the
    // sidedness of another media type).
    final initial = b.mediaCode == SignageCatalog.gsb && b.doubleSided != null
        ? (b.doubleSided! ? GsbVariant.double : GsbVariant.single)
        : null;
    final picked = await showGsbTypeSheet(context, initial: initial);
    if (picked == null || !mounted) return;
    final isDouble = picked == GsbVariant.double;
    if (!await _okToChange(c, b, m.code, isDouble ? 'GSB_DOUBLE' : 'GSB_SINGLE')) {
      return;
    }
    if (b.mediaCode != m.code) {
      b.doubleSided = isDouble;
      _selectMedia(c, b, m);
    } else if (b.doubleSided != isDouble) {
      c.setDoubleSided(widget.shopId, b, isDouble);
      _afterMediaChosen(b);
    } else {
      _afterMediaChosen(b);
    }
  }

  /// NLB asks for the frame type first (Single Frame = NON_LIT, Box Frame =
  /// NON_LIT_BOX). Cancel leaves the recce untouched; legacy NLB records
  /// without a subtype keep their behaviour until one is chosen.
  Future<void> _onNlbTap(AppController c, Board b, MediaType m) async {
    final initial = b.mediaCode == SignageCatalog.nlb
        ? NlbVariantX.fromKey(b.nlbSubtype)
        : null;
    final picked = await showNlbTypeSheet(context, initial: initial);
    if (picked == null || !mounted) return;
    if (!await _okToChange(c, b, m.code, picked.key)) return;
    if (b.mediaCode != m.code) {
      b.nlbSubtype = picked.key;
      b.doubleSided = picked == NlbVariant.boxFrame;
      _selectMedia(c, b, m);
    } else {
      if (b.nlbSubtype != picked.key) {
        c.setNlbSubtype(widget.shopId, b, picked.key);
      }
      _afterMediaChosen(b);
    }
  }

  void _selectMedia(AppController c, Board b, MediaType m) {
    if (b.mediaCode == m.code) {
      _afterMediaChosen(b);
      return;
    }
    b.mediaCode = m.code;
    // Sidedness / NLB frame type belong to GSB / NLB only: never carry them over to another media type (they would reach the server).
    if (m.code != SignageCatalog.gsb && m.code != SignageCatalog.nlb) {
      b.doubleSided = null;
    }
    if (m.code != SignageCatalog.nlb) b.nlbSubtype = null;
    // Never keep (or silently invent) an installation that is not valid for
    // the new media; the vendor must pick one.
    if (!SignageCatalog.allowsInstallation(b, b.installationCode)) {
      b.installationCode = null;
    }
    c.dropInvalidUnitInstallations(b);
    final pruned = _pruneAnswers(b);
    c.autoNameBoard(widget.shopId, b);
    c.touchBoard(
      widget.shopId,
      b,
      title: 'Board updated',
      message:
          '${b.name}: media set to ${m.shortName}'
          '${GsbBoard.isGsb(b) ? ' (${GsbBoard.variantOf(b)!.label})' : ''}.',
    );
    _notePruned(pruned);
    _afterMediaChosen(b);
  }

  Future<void> _mapLegacy(
    AppController c,
    Board b,
    String code,
    bool? doubleSided,
  ) async {
    final m = SignageCatalog.media(code);
    if (m == null) return;
    final ok = await confirmDialog(
      context,
      title: 'Map to ${m.name}?',
      message:
          'This media group will use the catalog media "${m.name}". The '
          'original type is kept in its history and submitted versions do '
          'not change.',
      confirmText: 'Map',
    );
    if (!ok || !mounted) return;
    c.mapLegacyMedia(widget.shopId, b, code, doubleSided: doubleSided);
    _notePruned(_pruneAnswers(b));
    c.touchBoard(widget.shopId, b);
  }

  /// Card selected state in Same Installation mode.
  bool _isPicked(Board b, String? code) =>
      code != null &&
      !SignageCatalog.hasMixedInstallations(b) &&
      SignageCatalog.primaryInstallation(b) == code;

  /// "Same Installation": applies [i] to the group and every board. Asks
  /// before replacing a different installation already chosen for a board.
  Future<void> _selectInstallation(
    AppController c,
    Board b,
    InstallationType i,
  ) async {
    if (i.code == SignageCatalog.otherInstallation) {
      final spec = await showOtherSpecDialog(
        context,
        title: context.t.otherInstallationTitle,
        hint: context.t.otherInstallationHint,
        initial: b.activeUnits.firstOrNull?.customInstallation,
      );
      if (spec == null || !mounted) return;
      if (!c.setCustomInstallationForAll(widget.shopId, b, spec)) return;
      final pruned = _pruneAnswers(b);
      c.touchBoard(widget.shopId, b);
      _notePruned(pruned);
      setState(() {
        _step = 3;
        _sectionCollapsed = false;
      });
      return;
    }
    final clash = b.activeUnits.any(
      (u) => u.installationCode != null && u.installationCode != i.code,
    );
    if (clash) {
      final ok = await confirmDialog(
        context,
        title: 'Use ${i.name} for all boards?',
        message:
            'Some boards already have a different installation. They will '
            'all be changed to ${i.name}.',
        confirmText: 'Apply to all',
      );
      if (!ok || !mounted) return;
    }
    c.setSameInstallation(widget.shopId, b, i.code);
    final pruned = _pruneAnswers(b);
    c.touchBoard(widget.shopId, b);
    _notePruned(pruned);
    setState(() => _step = 3);
  }

  Future<void> _pickUnitInstallation(
    AppController c,
    Board b,
    SignageUnit u,
    String code,
  ) async {
    if (code == SignageCatalog.otherInstallation) {
      final spec = await showOtherSpecDialog(
        context,
        title: context.t.otherInstallationTitle,
        hint: context.t.otherInstallationHint,
        initial: u.customInstallation,
      );
      if (spec == null || !mounted) return;
      if (!c.setCustomInstallationForUnit(widget.shopId, b, u, spec)) return;
    } else if (!c.setUnitInstallation(widget.shopId, b, u, code)) {
      return;
    }
    final pruned = _pruneAnswers(b);
    c.touchBoard(widget.shopId, b);
    _notePruned(pruned);
    setState(() {});
  }

  StepState _state(bool done, int index, bool editable, {bool error = false}) {
    if (done) return StepState.complete;
    if (error) return StepState.error;
    if (!editable) return StepState.disabled;
    return _step == index ? StepState.editing : StepState.indexed;
  }

  /// "Installation Measurements": the geometry inputs of each physical board
  /// for ITS installation (same answer keys / mirrors as before; shown here
  /// instead of the Site Questions form).
  List<Widget> _installationMeasurements(
    AppController c,
    Board board,
    SignageUnit u,
    bool editable,
  ) {
    final out = <Widget>[];
    final multi = board.activeUnits.length > 1;
    {
      final qs = SignageCatalog.measurementQuestionsFor(board, u);
      // Automatic ground-pole arrangement of THIS physical board only.
      final poles = InstallationPoles.forUnit(
        board.installationOf(u),
        board.widthOf(u),
        board.heightOf(u),
        board.unit,
      );
      if (qs.isEmpty && !poles.applicable) return out;
      out.add(
        Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 10),
          child: Text(
            multi
                ? context.uf('Installation Measurements – {0}', [
                    _unitNameL(context, board, u),
                  ])
                : context.t.installationMeasurements,
            key: Key('im_title_${u.id}'),
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: AdinnColors.red,
            ),
          ),
        ),
      );
      out.add(InstallationPoleSummary(poles: poles, unitKey: u.id));
      if (qs.isNotEmpty) {
        out.add(
          SiteQuestionsForm(
            key: ValueKey('im_${u.id}_${board.installationOf(u)}_$_copyTick'),
            questions: qs,
            answers: QuestionEquivalence.effectiveSiteAnswers(board, u),
            enabled: editable,
            onChanged: (id, v) =>
                c.setUnitAnswer(widget.shopId, board, u, id, v),
          ),
        );
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final shop = c.shop(widget.shopId);
    final board = c.board(widget.shopId, widget.boardId);
    if (shop == null || board == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const EmptyState(
          icon: Icons.search_off,
          title: 'Board not found',
        ),
      );
    }
    final editable = c.canEdit(shop);
    final media = SignageCatalog.media(board.mediaCode);
    final issueDetails = [
      ...c.boardIssueDetails(board),
      // Shop-level evidence: a shop that needs its overview is never "ready" on any of its media types until the SERVER holds a
      // valid one (saved on the phone / uploading / failed does not count). The server checks the same rule on submit.
      if (shopOverviewPending(c.liveLink(widget.shopId))) const BoardIssue(shopOverviewRequiredIssue, IssueSection.photos),
    ];
    final issues = [for (final i in issueDetails) i.text];
    final warnings = c.boardWarnings(board, shop.geo);
    // Site Questions are per physical board: its own installation + answers.
    final unit = _unit(board);
    final allQuestions = unit == null
        ? SignageCatalog.questionsFor(
            board.mediaCode,
            SignageCatalog.primaryInstallation(board),
          )
        : SignageCatalog.questionsForUnit(board, unit);
    // Geometry-only inputs live in the Installation step (Installation
    // Measurements), never twice.
    final questions = [
      for (final q in allQuestions)
        if (!VendorQuestionPolicy.isMeasurement(board.mediaCode, q.id)) q,
    ];
    // Stored answers completed by an earlier equivalent checklist answer.
    final unitAnswers = unit == null
        ? board.answers
        : QuestionEquivalence.effectiveSiteAnswers(board, unit);
    final sitePending = c.siteQuestionsPending(board);
    if (_step == BoardEditorScreen.siteQuestionsStep &&
        unit != null &&
        !_autoFillTried.contains(unit.id)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_autoFillTried.contains(unit.id)) {
          setState(() => _maybeAutoFill(shop, board, unit));
        }
      });
    }
    final multiUnit = board.activeUnits.length > 1;
    final diffInstall =
        multiUnit &&
        (_diffInstall ?? SignageCatalog.hasMixedInstallations(board));
    final legacyInstall = SignageCatalog.legacyInstallationOf(board);

    // The server's open correction of the SELECTED physical board (its own unit key; nothing for another board of the group).
    final fixOfUnit = !editable && unit != null ? c.correctionOf(widget.shopId, unit.id) : const <CorrectionTarget>[];
    final measureFix = fixOfUnit.any((t) => t.isMeasurement);
    final photoFix = fixOfUnit.any((t) => t.photos.isNotEmpty);

    // Board Details is the SECOND step (after Media Type).
    final detailsStep = Step(
      title: Text(context.t.stepBoardDetails),
      subtitle: measureFix
          ? Text(context.ui('Rework Required — measurement'), key: const Key('details_rework_subtitle'), style: const TextStyle(color: AdinnColors.red, fontWeight: FontWeight.w700))
          : Text(
              _detailsDone(board)
                  ? _detailsSummary(board)
                  : 'Board name, quantity and measurements',
            ),
      state: _state(
        _detailsDone(board),
        BoardEditorScreen.boardDetailsStep,
        editable,
        error: _detailsInvalid(board) || measureFix,
      ),
      isActive: _step >= BoardEditorScreen.boardDetailsStep,
      // A measurement rework (2026-12-08) lives INSIDE Board Details, in this order: Rework Required + reviewer feedback, the board's
      // existing details (read only), then Measurement Fix Only with only the fields the reviewer named. Nothing floats above.
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (measureFix) BoardReworkNotice(key: Key('board_rework_notice_measure_${unit!.id}'), shopId: widget.shopId, unitKey: unit.id, measurement: true),
          _BoardDetailsForm(
            shopId: widget.shopId,
            board: board,
            name: _name,
            w: _w,
            h: _h,
            enabled: editable,
            onChanged: () => c.touchBoard(widget.shopId, board),
            onSizeSynced: () => setState(() => _syncSize(board)),
          ),
          if (measureFix)
            BoardCorrectionBar(
              key: ValueKey('corr_details_${unit!.id}'),
              shopId: widget.shopId,
              unitKey: unit.id,
              place: CorrectionPlace.boardDetails,
              boardTitle: board.unitTitle(unit),
            ),
        ],
      ),
    );

    final steps = <Step>[
      Step(
        title: Text(context.t.stepMediaType),
        subtitle: Text(
          media == null
              ? 'Choose one of ${SignageCatalog.selectableCodes.length} media types'
              : GsbBoard.isExplicit(board)
              ? '${media.name} · ${GsbBoard.variantOf(board)!.label}'
              : NlbVariantX.fromKey(board.nlbSubtype) != null && board.isNlb
              ? '${media.name} · ${NlbVariantX.fromKey(board.nlbSubtype)!.label}'
              : media.name,
        ),
        state: _state(
          _mediaDone(board),
          BoardEditorScreen.mediaTypeStep,
          editable,
        ),
        isActive: _step >= BoardEditorScreen.mediaTypeStep,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (SignageCatalog.isLegacy(board.mediaCode))
              _LegacyMediaCard(
                board: board,
                editable: editable,
                onMap: (code, sides) => _mapLegacy(c, board, code, sides),
              ),
            // Single board: the 7 media + Other. Double board (GSB / NLB double
            // picked in the sheet, or a double-sided type): the double types.
            BoardMediaGrid(
              selected: board.mediaCode,
              doubleSided: SignageCatalog.isDoubleSided(board),
              enabled: editable,
              onSelect: (m) => _onMediaTap(c, board, m),
            ),
            // GSB: the board type comes from the selection sheet (one
            // source of truth); the summary reopens it.
            if (GsbBoard.isGsb(board))
              _GsbVariantSummary(
                board: board,
                enabled: editable,
                onChange: () => _onMediaTap(c, board, media!),
              )
            else if (board.isNlb && board.nlbSubtype != null)
              _NlbVariantSummary(
                variant: NlbVariantX.fromKey(board.nlbSubtype)!,
                enabled: editable,
                onChange: () => _onMediaTap(c, board, media!),
              )
            else if (media?.sidedness == MediaSidedness.selectable)
              _SidednessChoice(
                doubleSided: board.doubleSided ?? false,
                enabled: editable,
                onChanged: (v) => c.setDoubleSided(widget.shopId, board, v),
              ),
          ],
        ),
      ),
      detailsStep,
      Step(
        title: Text(context.t.stepInstallationType),
        subtitle: Text(
          SignageCatalog.hasMixedInstallations(board)
              ? _installationSummaryL(context, board)
              : context.installationLabel(
                  SignageCatalog.installation(
                        SignageCatalog.primaryInstallation(board),
                      )?.name ??
                      '',
                ),
        ),
        state: _state(_installDone(board), 2, editable),
        isActive: _step >= 2,
        content: media == null
            ? Text(context.t.selectMediaFirst)
            : SignageCatalog.choicesForBoard(board).isEmpty &&
                  legacyInstall == null
            ? Text(
                'Installation options for ${media.shortName} are not '
                'configured yet (pending approval).',
                key: const Key('inst_unconfigured'),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (multiUnit)
                    InstallationModeSwitch(
                      different: diffInstall,
                      enabled: editable,
                      onChanged: (v) => setState(() => _diffInstall = v),
                    ),
                  if (diffInstall)
                    UnitInstallationPicker(
                      board: board,
                      choices: SignageCatalog.choicesForBoard(board),
                      enabled: editable,
                      onPick: (u, code) =>
                          _pickUnitInstallation(c, board, u, code),
                    )
                  else
                    for (final choice in SignageCatalog.choicesForBoard(
                      board,
                    )) ...[
                      if (choice.art == InstallationArt.generic)
                        _OptionTile(
                          key: Key('inst_${choice.code}'),
                          icon: choice.icon ?? Icons.help_outline,
                          title: choice.code == SignageCatalog.otherInstallation
                              ? context.t.otherInstallation
                              : context.tq(choice.name),
                          subtitle:
                              choice.code == SignageCatalog.otherInstallation
                              ? ''
                              : context.installationDescription(
                                  choice.description,
                                ),
                          selected: _isPicked(board, choice.code),
                          onTap: editable && choice.canPersist
                              ? () => _selectInstallation(
                                  c,
                                  board,
                                  SignageCatalog.installation(choice.code)!,
                                )
                              : null,
                        )
                      else
                        InstallationChoiceCard(
                          key: Key('inst_${choice.code ?? 'hanging_mount'}'),
                          choice: choice,
                          selected: _isPicked(board, choice.code),
                          enabled: editable,
                          onTap: () {
                            // No approved backend value yet: show the option,
                            // but never persist an invented code.
                            if (!choice.canPersist) {
                              showSnack(
                                context,
                                context.ui(
                                  'Hanging Mount needs an approved backend '
                                  'installation code before it can be saved. '
                                  'Nothing was changed.',
                                ),
                                error: true,
                              );
                              return;
                            }
                            _selectInstallation(
                              c,
                              board,
                              SignageCatalog.installation(choice.code)!,
                            );
                          },
                        ),
                    ],
                  // Old GSB records keep their original value on screen; it
                  // is only replaced when the vendor explicitly picks a card.
                  if (legacyInstall != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: _OptionTile(
                        key: Key('inst_legacy_${legacyInstall.code}'),
                        icon: legacyInstall.icon,
                        title: '${legacyInstall.name} (saved earlier)',
                        subtitle:
                            '${legacyInstall.description} Kept as recorded – '
                            'choose a new card above to change it.',
                        selected: true,
                        onTap: null,
                      ),
                    ),
                ],
              ),
      ),
      Step(
        title: Text(context.t.stepSiteQuestions),
        subtitle: Text(
          _installDone(board)
              ? '$sitePending required pending'
              : 'Loaded after installation',
          key: const Key('site_questions_subtitle'),
        ),
        state: _state(
          _questionsDone(board),
          BoardEditorScreen.siteQuestionsStep,
          editable,
        ),
        isActive: _step >= BoardEditorScreen.siteQuestionsStep,
        content: unit == null || board.installationOf(unit) == null
            ? Text(
                context.ui('Select the installation type of this board first.'),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (board.activeUnits.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: UnitSelector(
                        board: board,
                        selectedId: unit.id,
                        pendingOf: (u) => c.siteQuestionsPendingFor(board, u),
                        flaggedUnitIds: _flaggedUnits(c, board),
                        onSelect: (u) => _selectUnit(board, u),
                      ),
                    ),
                  Text(
                    '${_unitNameL(context, board, unit)} · '
                    '${context.installationLabel(SignageCatalog.installation(board.installationOf(unit))?.name ?? '—')}'
                    ' · ${context.uf('{0} required pending', [c.siteQuestionsPendingFor(board, unit)])}',
                    key: const Key('unit_questions_header'),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (editable &&
                      shop.boards.any(
                        (o) =>
                            o.mediaCode != null &&
                            o.activeUnits.any(
                              (x) => !(o.id == board.id && x.id == unit.id),
                            ),
                      ))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('copy_common_answers'),
                        icon: const Icon(Icons.copy_all_outlined),
                        label: Text(context.ui('Copy Common Answers')),
                        onPressed: () async {
                          final n = await showCopyCommonAnswersSheet(
                            context,
                            target: (board, unit),
                            candidates: [
                              for (final o in shop.boards)
                                for (final x in o.activeUnits) (o, x),
                            ],
                            onCopy: (src, overwrite) => c.copyCommonAnswers(
                              widget.shopId,
                              src.$1,
                              board,
                              overwrite: overwrite,
                              sourceUnit: src.$2,
                              targetUnit: unit,
                            ),
                          );
                          if (n > 0 && mounted) {
                            setState(() => _copyTick++);
                            showSnack(
                              context,
                              context.uf('{0} answer(s) copied.', [n]),
                            );
                          }
                        },
                      ),
                    ),
                  if (_autoFillNote[unit.id] != null)
                    Container(
                      key: const Key('autofill_note'),
                      margin: const EdgeInsets.only(top: 8, bottom: 12),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AdinnColors.canvas,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AdinnColors.line),
                      ),
                      child: Text(
                        _autoFillNote[unit.id]!,
                        style: const TextStyle(fontSize: 12.5, height: 1.35),
                      ),
                    ),
                  const SizedBox(height: 6),
                  // Geometry inputs of THIS board for its installation, kept out
                  // of the Site Questions list below.
                  ..._installationMeasurements(c, board, unit, editable),
                  GstField(
                    key: const Key('gst_shop'),
                    shop: shop,
                    enabled: editable,
                  ),
                  // Placement location and per-board notes stay in the stored model
                  // and their separate notes workflow; they are not part of Site
                  // Questions any more (approved recce workflow correction).
                  SiteQuestionsForm(
                    key: ValueKey(
                      'sq_${unit.id}_${board.installationOf(unit)}_$_copyTick',
                    ),
                    questions: questions,
                    answers: unitAnswers,
                    enabled: editable,
                    sectionOf: (q) =>
                        SignageCatalog.questionSectionFor(board, unit, q),
                    autoFilled: _autoFilled[unit.id] ?? const {},
                    onChanged: (id, v) {
                      _autoFilled[unit.id]?.remove(id);
                      // Saved on THIS physical board only.
                      c.setUnitAnswer(widget.shopId, board, unit, id, v);
                    },
                  ),
                  // Earlier answers of the same question that disagree (never
                  // resolved silently).
                  for (final cf in QuestionEquivalence.conflicts(board, unit))
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 6),
                      child: Text(
                        'Earlier checklist answer for "${cf.site.label}" was '
                        '${cf.checklistText}. Choosing an answer above replaces it.',
                        key: Key('conflict_${cf.site.id}'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AdinnColors.warning,
                        ),
                      ),
                    ),
                  // Remaining checklist-only questions of this board (the ones that
                  // are not already a Site Question above) in the SAME form. Site
                  // evidence photos are collected in Site Photos & Annotation.
                  if (SiteChecklists.definitionFor(board.mediaCode) != null)
                    ChecklistForm(
                      key: ValueKey(
                        'cl_${unit.id}_${board.installationOf(unit)}_$_copyTick',
                      ),
                      shopId: widget.shopId,
                      board: board,
                      unit: unit,
                      editable: editable,
                      embedded: true,
                      hideIds: {
                        ...QuestionEquivalence.mappedChecklistIds(board, unit),
                        'site_evidence_photo',
                      },
                    ),
                  if (board.activeUnits.length > 1 &&
                      board.activeUnits.last.id != unit.id) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        key: const Key('save_next_board'),
                        icon: const Icon(Icons.arrow_forward),
                        label: Text(context.ui('Save & Next Board')),
                        onPressed: () async {
                          await c.flush();
                          if (!mounted) return;
                          final i = board.activeUnits.indexWhere(
                            (x) => x.id == unit.id,
                          );
                          _selectUnit(board, board.activeUnits[i + 1]);
                        },
                      ),
                    ),
                  ],
                  if (board.activeUnits.length > 1 && sitePending > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        [
                          for (final u in board.activeUnits)
                            if (c.siteQuestionsPendingFor(board, u) > 0)
                              '${SignageCatalog.unitName(board, u)}: '
                                  '${c.siteQuestionsPendingFor(board, u)} pending',
                        ].join(' · '),
                        key: const Key('units_pending_summary'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: AdinnColors.warning,
                        ),
                      ),
                    ),
                ],
              ),
      ),
      // Optional, shop-level (one record for every media group and board of this shop): never counted as pending.
      Step(
        title: Text(context.ui('Sales Manager Details')),
        subtitle: ListenableBuilder(
          listenable: _sales ?? const _NoListenable(),
          builder: (_, _) => Text(context.ui(salesManagerSummary(_sales)), key: const Key('sales_manager_subtitle')),
        ),
        state: _sales != null && _sales!.hasAny
            ? StepState.complete
            : (_step == BoardEditorScreen.salesManagerStep ? StepState.editing : StepState.indexed),
        isActive: _step >= BoardEditorScreen.salesManagerStep,
        content: SalesManagerSection(shopId: widget.shopId, enabled: editable),
      ),
      Step(
        title: Text(context.t.stepSitePhotos),
        subtitle: Text(
          () {
            // Quantity > 1: each physical board has its own count (its own photos, its own marking), not the group's total.
            final req = unit != null && board.activeUnits.length > 1
                ? board.photoRequirementOf(unit)
                : board.photoRequirement;
            return (photoFix ? '${context.ui('Rework Required')} • ' : '') +
                context.uf('Photos: {0} / {1} • Boards Marked: {2} / {3}', [
                  req.photoCount,
                  PhotoRequirement.minPhotos,
                  req.markedCount,
                  req.totalUnits,
                ]) +
                (unit != null && board.activeUnits.length > 1
                    ? ' • ${board.unitTitle(unit)}'
                    : '') +
                (req.isComplete
                    ? ' • ${context.ui('Photo evidence complete')}'
                    : '');
          }(),
        ),
        state: _state(board.photoRequirement.photoCount > 0, BoardEditorScreen.photosStep, editable, error: photoFix),
        isActive: _step >= BoardEditorScreen.photosStep,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (photoFix) BoardReworkNotice(key: Key('board_rework_notice_photos_${unit!.id}'), shopId: widget.shopId, unitKey: unit.id, measurement: false),
            PhotoSection(
              unitId: unit?.id,
              shopId: widget.shopId,
              board: board,
              editable: editable,
              focusPhotoId: board.id == widget.boardId ? widget.initialPhotoId : null,
              onBoardSizeApplied: () => setState(() => _syncSize(board)),
            ),
            if (photoFix)
              BoardCorrectionBar(
                key: ValueKey('corr_photos_${unit!.id}'),
                shopId: widget.shopId,
                unitKey: unit.id,
                place: CorrectionPlace.sitePhotos,
                boardTitle: board.unitTitle(unit),
              ),
            if (board.previews.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                context.ui('Live previews, AR captures & exports'),
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              PreviewGallery(
                board: board,
                shopId: widget.shopId,
                editable: editable,
              ),
            ],
          ],
        ),
      ),
      Step(
        title: Text(context.t.stepVoiceNotes),
        subtitle: Text(
          '${board.voiceNotes.length} voice • ${board.textNote.isEmpty ? 'no' : '1'} text',
        ),
        state: _state(
          board.voiceNotes.isNotEmpty || board.textNote.isNotEmpty,
          BoardEditorScreen.notesStep,
          editable,
        ),
        isActive: _step >= BoardEditorScreen.notesStep,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('board_text_note'),
              controller: _note,
              inputFormatters: lengthFormat(maxNoteLength),
              enabled: editable,
              maxLines: 4,
              minLines: 2,
              decoration: InputDecoration(
                labelText: context.ui('Text note'),
                hintText: context.ui(
                  'Obstructions, owner requests, electrical points…',
                ),
                alignLabelWithHint: true,
              ),
              onChanged: (t) {
                board.textNote = t;
                c.touchBoard(widget.shopId, board);
              },
            ),
            const SizedBox(height: 12),
            VoiceNotesSection(
              shopId: widget.shopId,
              board: board,
              editable: editable,
            ),
          ],
        ),
      ),
      Step(
        title: Text(context.t.stepDrawing),
        subtitle: Text(
          board.drawingPath == null ? 'Auto-generated' : 'Drawing saved',
        ),
        state: board.drawingPath != null
            ? StepState.complete
            : (_step == BoardEditorScreen.drawingStep ? StepState.editing : StepState.indexed),
        isActive: _step >= BoardEditorScreen.drawingStep,
        content: _DrawingsStep(board: board, onOpen: _openView),
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        // The board being edited: its own name when the group has several.
        title: Text(
          unit != null && board.activeUnits.length > 1
              ? _unitNameL(context, board, unit)
              : _boardNameL(context, board),
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (editable)
            IconButton(
              key: const Key('save_draft'),
              tooltip: context.ui('Save as Draft'),
              icon: const Icon(Icons.save_outlined),
              onPressed: () => _saveDraftNow(board),
            ),
          IconButton(
            tooltip: context.ui('2D drawing'),
            icon: const Icon(Icons.architecture),
            onPressed: () => _openView(BoardView.drawing2d),
          ),
          IconButton(
            tooltip: context.ui('3D preview'),
            icon: const Icon(Icons.view_in_ar),
            onPressed: () => _openView(BoardView.preview3d),
          ),
          const LanguageSwitcher(),
        ],
      ),
      body: Column(
        children: [
          if (shop.boards.isNotEmpty || editable)
            MediaTabs(
              controller: c,
              // The current media group is ALWAYS visible, even when it is
              // the only group. The tab shows its real status/quantity.
              boards: shop.boards,
              shopId: widget.shopId,
              currentId: board.id,
              onSelect: (o) => _switchTo(shop, board, o),
              onAdd: editable ? () => _addMedia(shop, board) : null,
            ),
          // Physical boards of this media group: each opens its own data.
          if (board.activeUnits.length > 1 && unit != null)
            Container(
              color: Colors.white,
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
              child: UnitSelector(
                key: const Key('board_unit_bar'),
                keyPrefix: 'unit_bar',
                board: board,
                selectedId: unit.id,
                pendingOf: (u) =>
                    issueDetails.where((i) => i.unitId == u.id).length,
                flaggedUnitIds: _flaggedUnits(c, board),
                onSelect: (u) => _selectUnit(board, u),
              ),
            ),
          _Header(
            shopName: context.shopName(shop),
            board: board,
            details: issueDetails,
            onIssueTap: (i) => _goToIssue(board, i),
            issues: issues,
            warnings: warnings,
            readOnly: !editable,
            // Derived from the server's correction scope of this media group (photo and / or measurement), never from the shop status.
            correction: !editable && c.correctionBoardIdsOf(widget.shopId).contains(board.id),
            correctionKinds: {
              for (final t in c.correctionTargetsOf(widget.shopId))
                if (t.mediaKey == board.id) ...[if (t.photos.isNotEmpty) 'photo', if (t.isMeasurement) 'measurement'],
            },
            onRemoveMedia: editable ? () => _removeMedia(shop, board) : null,
          ),
          Expanded(
            // Clip scrolled steps to the stepper area: unclipped content
            // slid under the AppBar / unit bar and could not be tapped.
            child: Stepper(
              clipBehavior: Clip.hardEdge,
              steps: _sectionCollapsed
                  ? [
                      for (final s in steps)
                        Step(
                          title: s.title,
                          subtitle: s.subtitle,
                          state: s.state,
                          isActive: s.isActive,
                          content: const SizedBox.shrink(),
                        ),
                    ]
                  : steps,
              currentStep: _step,
              // Keep the expanded form fully to the right of the timeline
              // gutter so labels never cross the red stepper line.
              contentPadding: _sectionCollapsed
                  ? const EdgeInsets.fromLTRB(56, 0, 16, 0)
                  : const EdgeInsets.fromLTRB(56, 4, 16, 16),
              onStepTapped: (i) => setState(() {
                if (i == _step && !_sectionCollapsed) {
                  _sectionCollapsed = true; // tap active heading again -> close
                } else {
                  _step = i;
                  _sectionCollapsed = false;
                }
              }),
              onStepContinue: () {
                setState(() => _sectionCollapsed = false);
                if (_step < steps.length - 1) {
                  setState(() => _step++);
                } else {
                  _onDone();
                }
              },
              onStepCancel: _step == 0
                  ? null
                  : () => setState(() {
                      _sectionCollapsed = false;
                      _step--;
                    }),
              controlsBuilder: (context, details) {
                // Rework of this physical board (server correction scope, shop locked): no normal wizard buttons. Board Details of a
                // measurement + photo rework shows Next only (after the correction is saved); every other step shows none, the
                // Submit Rework button lives in the correction bar. Normal recce keeps Next / Back.
                final fix = !editable && unit != null ? c.correctionOf(widget.shopId, unit.id) : const <CorrectionTarget>[];
                if (fix.isNotEmpty) {
                  final needsPhotos = fix.any((t) => t.photos.isNotEmpty);
                  final measurement = fix.any((t) => t.isMeasurement);
                  if (_sectionCollapsed || !(details.stepIndex == BoardEditorScreen.boardDetailsStep && measurement && needsPhotos)) return const SizedBox.shrink();
                  final saved = c.correctionProgressOf(widget.shopId, unit!.id).measurementSaved;
                  return Padding(
                    padding: const EdgeInsets.only(top: 12, bottom: 4),
                    child: FilledButton(
                      key: const Key('rework_next'),
                      style: FilledButton.styleFrom(minimumSize: const Size(72, 46)),
                      onPressed: saved ? () => setState(() { _sectionCollapsed = false; _step = BoardEditorScreen.photosStep; }) : null,
                      child: Text(context.t.next),
                    ),
                  );
                }
                return _sectionCollapsed
                  // Collapsed: heading + summary + status only (no floating
                  // Next / Back buttons or empty gap).
                  ? const SizedBox.shrink()
                  : Padding(
                padding: const EdgeInsets.only(top: 20, bottom: 4),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    FilledButton(
                      key: Key('step_next_${details.stepIndex}'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(72, 46),
                      ),
                      onPressed: details.onStepContinue,
                      child: Text(
                        details.stepIndex == steps.length - 1
                            ? context.t.done
                            : context.t.next,
                      ),
                    ),
                    if (details.stepIndex > 0)
                      TextButton(
                        key: Key('step_back_${details.stepIndex}'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(64, 46),
                        ),
                        onPressed: details.onStepCancel,
                        child: Text(context.t.back),
                      ),
                  ],
                ),
              );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Illustrative drawing readiness of the SELECTED physical board only:
  /// its media and its own installation. Site questions, photos or other
  /// boards / media groups never block an illustrative preview.
  bool _openingView = false;

  /// 2D Drawing / 3D Preview / Camera AR for this media group. ONE board
  /// opens directly; several boards ask which one(s) first. Readiness is
  /// evaluated per physical board (its own installation and size).
  Future<void> _openView(BoardView view) async {
    if (_openingView) return; // repeated taps never stack viewers
    final b = _ctl.board(widget.shopId, widget.boardId);
    if (b == null) return;
    final units = b.activeUnits;
    final ready = SignageCatalog.drawingReadyUnits(b);
    if (ready.isEmpty) {
      final why = units.isEmpty
          ? 'Add a board first'
          : SignageCatalog.unitDrawingBlocker(b, units.first) ??
                'Not ready yet';
      showSnack(context, why, error: true);
      final u = units.firstOrNull;
      setState(() {
        if (u != null) _unitId = u.id;
        _step = b.mediaCode == null
            ? BoardEditorScreen.mediaTypeStep
            : (u != null && b.installationOf(u) == null)
            ? BoardEditorScreen.installationStep
            : BoardEditorScreen.boardDetailsStep;
      });
      return;
    }
    _openingView = true;
    try {
      List<String>? ids;
      if (units.length == 1) {
        ids = [units.first.id];
      } else {
        ids = await showBoardPicker(
          context,
          board: b,
          view: view,
          initialUnitId: _unit(b)?.id,
        );
      }
      if (ids == null || ids.isEmpty || !mounted) return;
      if (ids.length == 1) _unitId = ids.first;
      if (view == BoardView.cameraAr) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => CameraArScreen(
              shopId: widget.shopId,
              boardId: b.id,
              unitId: ids!.first,
            ),
          ),
        );
      } else {
        await Navigator.of(context).push(
          boardViewerRoute(
            shopId: widget.shopId,
            boardId: b.id,
            view: view,
            unitIds: ids,
            board: b,
          ),
        );
      }
      if (mounted) setState(() => _syncSize(b));
    } finally {
      _openingView = false;
    }
  }

  bool _doneBusy = false;

  /// Step of the first blocker of [u] (its own issues, then group-level).
  IssueSection? _firstBlockerSection(Board b, SignageUnit u) {
    for (final i in _ctl.boardIssueDetails(b)) {
      if (i.unitId == u.id) return i.section;
    }
    for (final i in _ctl.boardIssueDetails(b)) {
      if (i.unitId == null) return i.section;
    }
    return null;
  }

  /// Blocking issues that stop physical board [u] from being complete: its
  /// own and the group-level ones (media, photos, shared size).
  List<BoardIssue> _blockersOf(Board b, SignageUnit u) => [
    for (final i in _ctl.boardIssueDetails(b))
      if (i.unitId == u.id || i.unitId == null) i,
  ];

  /// DONE: save, validate the selected board, then open the next incomplete
  /// board of this media group, then the next incomplete media group, or
  /// return to Shop Details when everything is complete. Never submits.
  Future<void> _onDone() async {
    if (_doneBusy) return;
    final b = _ctl.board(widget.shopId, widget.boardId);
    final shop = _ctl.shop(widget.shopId);
    if (b == null || shop == null) return;
    _doneBusy = true;
    try {
      final editable = _ctl.canEdit(shop);
      if (editable) {
        // Await the real write; a failure keeps the vendor on this board.
        await _ctl.retrySave();
        if (!mounted) return;
        if (_ctl.storageError != null) {
          showSnack(
            context,
            context.ui(
              'Could not save on this device. Nothing was lost – tap DONE '
              'again to retry.',
            ),
            error: true,
          );
          return;
        }
      }
      final cur = _unit(b);
      if (cur == null) {
        Navigator.of(context).maybePop();
        return;
      }
      final mine = _blockersOf(b, cur);
      if (editable && mine.isNotEmpty) {
        // Not complete: show the real pending requirements, tap to fix.
        await showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          builder: (sheet) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                key: const Key('done_pending_sheet'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${SignageCatalog.unitName(b, cur)} is not complete',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  for (final i in mine)
                    _IssueTile(
                      board: b,
                      issue: i,
                      onTap: () {
                        Navigator.of(sheet).pop();
                        _goToIssue(b, i);
                      },
                    ),
                ],
              ),
            ),
          ),
        );
        return;
      }
      // Next incomplete board after this one (then any earlier one); done
      // boards are not reopened and incomplete ones are not skipped.
      final units = b.activeUnits;
      final at = units.indexWhere((u) => u.id == cur.id);
      final order = [...units.skip(at + 1), ...units.take(at)];
      final next = order.where((u) => _blockersOf(b, u).isNotEmpty).firstOrNull;
      if (next != null) {
        final section = _firstBlockerSection(b, next);
        _selectUnit(b, next);
        setState(() {
          _step = section == null
              ? BoardEditorScreen.boardDetailsStep
              : BoardEditorScreen.stepFor(section);
        });
        return;
      }
      // This media group is complete: open the next incomplete media group
      // (shop order = selection order, then wrap to earlier ones).
      final boards = shop.boards;
      final bi = boards.indexWhere((x) => x.id == b.id);
      final groups = [...boards.skip(bi + 1), ...boards.take(bi)];
      for (final g in groups) {
        final u = g.activeUnits
            .where((u) => _blockersOf(g, u).isNotEmpty)
            .firstOrNull;
        if (u == null) continue;
        final section = _firstBlockerSection(g, u);
        _ctl.editorStep[b.id] = _step;
        await Navigator.of(context).pushReplacement(
          PageRouteBuilder<void>(
            pageBuilder: (_, _, _) => BoardEditorScreen(
              shopId: widget.shopId,
              boardId: g.id,
              initialUnitId: u.id,
              initialStep: section == null
                  ? BoardEditorScreen.boardDetailsStep
                  : BoardEditorScreen.stepFor(section),
            ),
            transitionDuration: Duration.zero,
          ),
        );
        return;
      }
      if (mounted) Navigator.of(context).maybePop();
    } finally {
      _doneBusy = false;
    }
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.shopName,
    required this.board,
    required this.issues,
    required this.warnings,
    required this.readOnly,
    this.correction = false,
    this.correctionKinds = const {},
    this.details = const [],
    this.onIssueTap,
    this.onRemoveMedia,
  });

  /// Removes the selected media type (null = not allowed).
  final VoidCallback? onRemoveMedia;

  final String shopName;
  final Board board;
  final List<String> issues;

  /// Same blocking issues with the board / section that resolves each one.
  final List<BoardIssue> details;
  final ValueChanged<BoardIssue>? onIssueTap;
  final List<String> warnings;
  final bool readOnly;

  /// The shop is locked under review, but a rejected photo of THIS board may be replaced now (the server decides what).
  final bool correction;

  /// What the open correction of this media group asks for: 'photo' and / or 'measurement'.
  final Set<String> correctionKinds;

  @override
  Widget build(BuildContext context) {
    final ok = issues.isEmpty && !correction;
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            shopName,
            style: const TextStyle(color: AdinnColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: issues.isEmpty && warnings.isEmpty
                      ? null
                      : () => showModalBottomSheet<void>(
                          context: context,
                          showDragHandle: true,
                          isScrollControlled: true,
                          builder: (sheet) => SafeArea(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    context.ui('Board checklist'),
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  // Blocking issues: tap opens the board and
                                  // section that resolves it.
                                  if (details.length == issues.length &&
                                      onIssueTap != null)
                                    for (final i in details)
                                      _IssueTile(
                                        board: board,
                                        issue: i,
                                        onTap: () {
                                          Navigator.of(sheet).pop();
                                          onIssueTap!(i);
                                        },
                                      )
                                  else
                                    IssueList(items: issues),
                                  if (warnings.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      context.ui('Suggestions (not blocking)'),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: AdinnColors.muted,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                  ],
                                  IssueList(items: warnings, warning: true),
                                ],
                              ),
                            ),
                          ),
                        ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Icon(
                          correction ? Icons.flag : ok ? Icons.check_circle : Icons.error_outline,
                          size: 18,
                          color: correction ? AdinnColors.red : ok ? AdinnColors.success : AdinnColors.warning,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            correction
                                ? context.ui(correctionKinds.length > 1
                                      ? 'Rework required — photo and measurement'
                                      : correctionKinds.contains('measurement')
                                      ? 'Rework required — correct the measurement'
                                      : 'Rework required — replace the rejected photo')
                                : ok
                                ? (warnings.isEmpty
                                      ? context.t.boardReady
                                      : 'Ready • ${warnings.length} suggestion(s)')
                                : context.t.pendingItems(issues.length),
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: correction
                                  ? AdinnColors.red
                                  : ok
                                  ? AdinnColors.success
                                  : AdinnColors.warning,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (readOnly)
                // Only the rejected photo can be replaced; every other field of this board stays locked.
                TagChip(
                  correction
                      ? context.ui(correctionKinds.length > 1
                            ? 'Photo & measurement fix'
                            : correctionKinds.contains('measurement')
                            ? 'Measurement fix only'
                            : 'Photo fix only')
                      : 'Read only',
                  icon: correction ? Icons.edit_outlined : Icons.lock_outline,
                ),
              if (onRemoveMedia != null)
                IconButton(
                  key: const Key('remove_media'),
                  tooltip: context.t.removeMediaTooltip,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(
                    Icons.delete_outline,
                    color: AdinnColors.red,
                  ),
                  onPressed: onRemoveMedia,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One tappable blocking issue in the Board checklist sheet.
class _IssueTile extends StatelessWidget {
  const _IssueTile({
    required this.board,
    required this.issue,
    required this.onTap,
  });

  final Board board;
  final BoardIssue issue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final u = board.unitById(issue.unitId);
    final where = switch (issue.section) {
      IssueSection.media => context.t.stepMediaType,
      IssueSection.details => context.t.stepBoardDetails,
      IssueSection.installation => context.t.stepInstallationType,
      IssueSection.questions => context.t.stepSiteQuestions,
      IssueSection.photos => context.t.stepSitePhotos,
    };
    return InkWell(
      key: Key('issue_${issue.section.name}_${issue.unitId ?? 'group'}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline, size: 18, color: AdinnColors.red),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                [
                  if (u != null && board.activeUnits.length > 1)
                    '${SignageCatalog.unitName(board, u)}: ',
                  context.ui(issue.text),
                  '  → $where',
                ].join(),
                style: const TextStyle(
                  color: AdinnColors.red,
                  fontSize: 13.5,
                  height: 1.35,
                ),
              ),
            ),
            const Icon(Icons.chevron_right, size: 18, color: AdinnColors.muted),
          ],
        ),
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? AdinnColors.redLight : Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? AdinnColors.red : AdinnColors.line,
                width: selected ? 2 : 1,
              ),
            ),
            child: Row(
              children: [
                Icon(icon, color: AdinnColors.red),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AdinnColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  color: selected ? AdinnColors.red : AdinnColors.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BoardDetailsForm extends StatelessWidget {
  const _BoardDetailsForm({
    required this.shopId,
    required this.board,
    required this.name,
    required this.w,
    required this.h,
    required this.enabled,
    required this.onChanged,
    required this.onSizeSynced,
  });

  final String shopId;
  final Board board;
  final TextEditingController name;
  final TextEditingController w;
  final TextEditingController h;
  final bool enabled;
  final VoidCallback onChanged;
  final VoidCallback onSizeSynced;

  /// Changing the display unit must not change the physical board size.
  /// Values are rounded to 6 decimals to prevent drift on repeated switches.
  void _setUnit(MeasureUnit next) {
    if (next == board.unit) return;
    final old = board.unit;
    double? convert(double? value) {
      if (value == null) return null;
      final converted = next.fromFeet(old.toFeet(value));
      return double.parse(converted.toStringAsFixed(6));
    }

    board.width = convert(board.width);
    board.height = convert(board.height);
    for (final u in board.units) {
      u.width = convert(u.width);
      u.height = convert(u.height);
    }
    board.unit = next;
    onSizeSynced();
    onChanged();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('board_details_content'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The step heading already says "Board Details"; the old compact
        // form starts directly with the Board Name field.
        Text(
          context.ui('Board Name'),
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('board_name'),
          controller: name,
          inputFormatters: lengthFormat(maxBoardNameLength),
          enabled: enabled,
          decoration: InputDecoration(
            hintText: context.ui('Board 1'),
            prefixIcon: const Icon(Icons.label_outline),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: Colors.grey.shade400),
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 12),
          ),
          onChanged: (t) {
            board.name = t.trim().isEmpty ? 'Board' : t.trim();
            onChanged();
          },
        ),
        const SizedBox(height: 16),
        Text(
          context.ui('Measurement Unit'),
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        const SizedBox(height: 8),
        _UnitSelector(
          selected: board.unit,
          enabled: enabled,
          onChanged: _setUnit,
        ),
        const SizedBox(height: 16),
        QuantitySizeSection(
          key: ValueKey(
            'qty_${board.id}_${board.unit.name}_'
            '${board.sizeMode.name}_${board.quantity}',
          ),
          shopId: shopId,
          board: board,
          w: w,
          h: h,
          enabled: enabled,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _UnitSelector extends StatelessWidget {
  const _UnitSelector({
    required this.selected,
    required this.enabled,
    required this.onChanged,
  });

  final MeasureUnit selected;
  final bool enabled;
  final ValueChanged<MeasureUnit> onChanged;

  @override
  Widget build(BuildContext context) {
    // One connected four-part control with dividers, a pale red selected
    // segment and a checkmark – the original Measurements appearance.
    return SegmentedButton<MeasureUnit>(
      key: const Key('measurement_unit_selector'),
      segments: [
        for (final u in MeasureUnit.values)
          ButtonSegment<MeasureUnit>(
            value: u,
            label: Text(u.label, key: Key('unit_${u.name}')),
          ),
      ],
      selected: {selected},
      multiSelectionEnabled: false,
      showSelectedIcon: true,
      style: SegmentedButton.styleFrom(
        foregroundColor: AdinnColors.ink,
        selectedForegroundColor: AdinnColors.ink,
        selectedBackgroundColor: AdinnColors.redLight,
        side: BorderSide(color: Colors.grey.shade400),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        padding: const EdgeInsets.symmetric(vertical: 12),
      ),
      onSelectionChanged: enabled
          ? (next) {
              if (next.isNotEmpty) onChanged(next.first);
            }
          : null,
    );
  }
}

class _DrawingsStep extends StatelessWidget {
  const _DrawingsStep({required this.board, required this.onOpen});

  final Board board;
  final Future<void> Function(BoardView view) onOpen;

  @override
  Widget build(BuildContext context) {
    // Ready when at least one physical board has what the drawing needs:
    // its OWN effective installation (unit override, else the group's) and
    // size. The group-level installation may legitimately be empty when the
    // boards use different installations.
    final ready = SignageCatalog.drawingReadyUnits(board).isNotEmpty;
    final blocker = board.activeUnits.isEmpty
        ? 'Add a board first.'
        : SignageCatalog.unitDrawingBlocker(board, board.activeUnits.first);
    final saved = board.drawingPath;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!ready)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Select media and installation type to generate drawings.'
              '${blocker == null ? '' : ' ($blocker)'}',
              key: const Key('drawings_blocker'),
              style: const TextStyle(color: AdinnColors.muted),
            ),
          ),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('open_2d'),
                onPressed: ready ? () => onOpen(BoardView.drawing2d) : null,
                icon: const Icon(Icons.architecture),
                label: Text(context.ui('2D Drawing')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('open_3d'),
                onPressed: ready ? () => onOpen(BoardView.preview3d) : null,
                icon: const Icon(Icons.view_in_ar),
                label: Text(context.ui('3D Preview')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('open_camera_ar'),
          onPressed: ready ? () => onOpen(BoardView.cameraAr) : null,
          icon: const Icon(Icons.camera_alt_outlined),
          label: Text(context.ui('Camera AR (live camera)')),
        ),
        if (saved != null && File(saved).existsSync()) ...[
          const SizedBox(height: 10),
          Text(
            context.ui('Saved drawing'),
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.file(File(saved), cacheWidth: 900),
          ),
        ],
      ],
    );
  }
}

/// Legacy media type notice with explicit mapping options.
class _LegacyMediaCard extends StatelessWidget {
  const _LegacyMediaCard({
    required this.board,
    required this.editable,
    required this.onMap,
  });

  final Board board;
  final bool editable;
  final void Function(String code, bool? doubleSided) onMap;

  @override
  Widget build(BuildContext context) {
    final mapping = SignageCatalog.legacyMapping(board.mediaCode);
    final media = SignageCatalog.media(board.mediaCode);
    return Container(
      key: const Key('legacy_media_card'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFFFCC80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Legacy media type: ${media?.name ?? board.mediaCode}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            '${mapping?.note ?? ''} Existing data stays as recorded until '
            'you map it explicitly.',
            style: const TextStyle(fontSize: 12.5),
          ),
          if (editable && (mapping?.candidates.isNotEmpty ?? false)) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final code in mapping!.candidates)
                  OutlinedButton(
                    key: Key('map_$code'),
                    onPressed: () => onMap(code, null),
                    child: Text(
                      'Map to ${SignageCatalog.media(code)?.shortName ?? code}',
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Selected GSB board type with a "Change" action (reopens the sheet).
class _GsbVariantSummary extends StatelessWidget {
  const _GsbVariantSummary({
    required this.board,
    required this.enabled,
    required this.onChange,
  });

  final Board board;
  final bool enabled;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    final explicit = GsbBoard.isExplicit(board);
    final variant = GsbBoard.variantOf(board)!;
    return Container(
      key: const Key('gsb_variant_summary'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: explicit ? AdinnColors.redLight : const Color(0xFFFFF8E1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: explicit ? AdinnColors.red : const Color(0xFFFFCC80),
        ),
      ),
      child: Row(
        children: [
          Icon(
            variant.isDouble ? Icons.flip : Icons.crop_landscape,
            color: AdinnColors.red,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  explicit ? variant.label : 'GSB board type not confirmed',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  explicit
                      ? (variant.isDouble
                            ? 'Two display faces on one physical board.'
                            : 'One display face (front artwork).')
                      : 'Older record shown as single-sided. Tap Change to '
                            'confirm the board type.',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AdinnColors.muted,
                  ),
                ),
              ],
            ),
          ),
          // Read only (submitted / rework of photos or measurements): the saved subtype is shown, no Change control.
          if (enabled)
            TextButton(
              key: const Key('gsb_variant_change'),
              onPressed: onChange,
              child: Text(context.ui('Change')),
            ),
        ],
      ),
    );
  }
}

/// Selected NLB frame type with a "Change" action (reopens the sheet).
class _NlbVariantSummary extends StatelessWidget {
  const _NlbVariantSummary({
    required this.variant,
    required this.enabled,
    required this.onChange,
  });

  final NlbVariant variant;
  final bool enabled;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('nlb_variant_summary'),
    margin: const EdgeInsets.only(top: 12),
    padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
    decoration: BoxDecoration(
      color: AdinnColors.redLight,
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: AdinnColors.red),
    ),
    child: Row(
      children: [
        Icon(
          variant == NlbVariant.boxFrame
              ? Icons.inventory_2_outlined
              : Icons.crop_landscape,
          color: AdinnColors.red,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            variant.label,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        if (enabled)
          TextButton(
            key: const Key('nlb_variant_change'),
            onPressed: onChange,
            child: Text(context.ui('Change')),
          ),
      ],
    ),
  );
}

/// Single / double-sided choice for Non-Lit boards (GSB uses the board
/// type sheet instead).
class _SidednessChoice extends StatelessWidget {
  const _SidednessChoice({
    required this.doubleSided,
    required this.enabled,
    required this.onChanged,
  });

  final bool doubleSided;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.ui('Display faces'),
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        // Read only: the saved choice alone, not the unused alternative.
        if (!enabled)
          Text(context.ui(doubleSided ? 'Double-sided' : 'Single-sided'), key: const Key('sides_saved'))
        else
        SegmentedButton<bool>(
          segments: [
            ButtonSegment(
              value: false,
              label: Text(context.ui('Single-sided'), key: Key('sides_single')),
            ),
            ButtonSegment(
              value: true,
              label: Text(context.ui('Double-sided'), key: Key('sides_double')),
            ),
          ],
          selected: {doubleSided},
          onSelectionChanged: enabled ? (v) => onChanged(v.first) : null,
        ),
        const SizedBox(height: 4),
        Text(
          context.ui(
            'Double-sided = two display faces on one physical board. Quantity '
            'still counts physical boards.',
          ),
          style: TextStyle(fontSize: 11.5, color: AdinnColors.muted),
        ),
      ],
    ),
  );
}

/// A [Listenable] that never changes (the sales manager step of an offline demo shop has nothing to listen to).
class _NoListenable implements Listenable {
  const _NoListenable();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}


/// Where a board's rework controls sit in the board editor (2026-12-08): the measurement fix inside Board Details, the photo-only
/// Submit Rework inside Site Photos. Exactly one Submit Rework per board: in Board Details when the board has a measurement item
/// (also when photos were rejected too), otherwise in Site Photos.
enum CorrectionPlace { boardDetails, sitePhotos }

String _stageName(String stage) => switch (stage) {
      'CS' => 'Client Servicing',
      'OPS' => 'Recce Operations',
      _ => stage,
    };

/// "Rework Required" with the reviewer's own words for ONE physical board (unit key): the measurement items ([measurement]) or the
/// rejected photos. Read from the server's correction scope; nothing when the board has no such item. Stays until the board is sent
/// (saving a correction never clears it).
class BoardReworkNotice extends StatelessWidget {
  const BoardReworkNotice({super.key, required this.shopId, required this.unitKey, required this.measurement});
  final String shopId;
  final String unitKey;
  final bool measurement;

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final targets = [
      for (final t in c.correctionOf(shopId, unitKey))
        if (measurement ? t.isMeasurement : t.photos.isNotEmpty) t,
    ];
    if (targets.isEmpty) return const SizedBox.shrink();
    final lines = <String>[
      for (final t in targets)
        for (final r in measurement ? t.fieldReasons : [for (final p in t.photos) p.reason])
          if (r.trim().isNotEmpty) '${context.ui(_stageName(t.stage))}: ${r.trim()}',
    ];
    return Container(
      key: Key('rework_notice_${measurement ? 'measure' : 'photos'}_$unitKey'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: AdinnColors.red.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(10), border: Border.all(color: AdinnColors.red.withValues(alpha: 0.5))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.flag, color: AdinnColors.red, size: 18),
          const SizedBox(width: 6),
          Expanded(child: Text(context.ui('Rework Required'), style: const TextStyle(fontWeight: FontWeight.w800, color: AdinnColors.red))),
        ]),
        const SizedBox(height: 4),
        Text(context.ui('Reviewer feedback'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
        if (lines.isEmpty)
          Text(context.ui(measurement ? 'Correct the measurement the reviewer named.' : 'Replace the rejected photo.'), style: const TextStyle(fontSize: 12.5))
        else
          for (final l in lines) Text(l, style: const TextStyle(fontSize: 12.5)),
      ]),
    );
  }
}

/// Board-wise rework while the shop is under review, for THIS physical board (unit key) only. [CorrectionPlace.boardDetails]: "Measurement
/// Fix Only" with the board's identity, only the fields the reviewer named (the others read only) and ONE button: Save Correction while
/// something is unsaved or another item of the board is still open, Submit Rework when every item is done. [CorrectionPlace.sitePhotos]:
/// the photo-only board's progress and its Submit Rework (enabled when every rejected photo has its uploaded, marked replacement); a
/// board that also has a measurement item only points to Board Details. Shows nothing when the server sent no matching correction.
/// The server checks every value again (scope, fields, completeness, idempotency).
class BoardCorrectionBar extends StatefulWidget {
  const BoardCorrectionBar({super.key, required this.shopId, required this.unitKey, required this.place, this.boardTitle});
  final String shopId;
  final String unitKey;
  final CorrectionPlace place;

  /// The board's name as the editor shows it (eg "GSB Single Side 02"); the server's unit id is added to it.
  final String? boardTitle;

  @override
  State<BoardCorrectionBar> createState() => _BoardCorrectionBarState();
}

class _BoardCorrectionBarState extends State<BoardCorrectionBar> {
  final _w = TextEditingController();
  final _h = TextEditingController();
  bool _busy = false;
  String? _seededFor;

  @override
  void dispose() {
    _w.dispose();
    _h.dispose();
    super.dispose();
  }

  static String _num(Object? v) => v is num ? (v == v.roundToDouble() ? v.toInt().toString() : v.toString()) : '';

  static bool _allows(List<CorrectionTarget> ms, String field) => ms.any((t) => t.allows(field));

  /// A typed value that differs from the saved correction (or nothing saved yet) still has to be saved before sending.
  bool _dirty(List<CorrectionTarget> ms) {
    final saved = ms.map((t) => t.draftMeasurement).nonNulls.firstOrNull;
    if (saved == null) return true;
    return (_allows(ms, 'width') && _w.text.trim() != _num(saved['width'])) || (_allows(ms, 'height') && _h.text.trim() != _num(saved['height']));
  }

  Future<void> _save(AppController c, List<CorrectionTarget> ms) async {
    if (_busy) return;
    // The board this save is for is fixed NOW: switching boards while it runs never moves the value to another board.
    final shopId = widget.shopId;
    final unitKey = widget.unitKey;
    double? read(TextEditingController t) {
      final v = double.tryParse(t.text.trim());
      return v != null && v.isFinite && v > 0 && v <= 10000 ? v : null;
    }

    final w = _allows(ms, 'width') ? read(_w) : null;
    final h = _allows(ms, 'height') ? read(_h) : null;
    if ((_allows(ms, 'width') && w == null) || (_allows(ms, 'height') && h == null)) {
      showSnack(context, context.ui('Enter a valid measurement (more than 0, up to 10000)'), error: true);
      return;
    }
    setState(() => _busy = true);
    final err = await c.saveCorrectionMeasurement(shopId, unitKey, width: w, height: h);
    if (!mounted) return;
    setState(() => _busy = false);
    showSnack(context, err ?? context.ui('Correction saved. Rework is still required until you submit this board.'), error: err != null);
  }

  Future<void> _submit(AppController c) async {
    if (_busy) return;
    final shopId = widget.shopId;
    final unitKey = widget.unitKey;
    final ok = await confirmDialog(
      context,
      title: context.ui('Submit Rework'),
      message: context.ui('Only this board goes back to review. Other boards and the shop version do not change.'),
      confirmText: context.ui('Submit Rework'),
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final out = await c.submitCorrection(shopId, unitKey: unitKey);
    if (!mounted) return;
    setState(() => _busy = false);
    final err = out == null ? context.ui('This shop is not connected.') : (out.problems.isEmpty ? null : out.problems.join(' '));
    showSnack(context, err ?? context.ui('Rework submitted. Pending review.'), error: err != null);
  }

  /// What is still open on this board, in words (shown under the button so nobody wonders why it says Save Correction).
  List<String> _left(BuildContext context, CorrectionProgress p, {required bool measurementDirty}) => [
        if (p.photosLeft > 0) context.uf('Replace {0} rejected photo(s) in Site Photos', [p.photosLeft]),
        if (p.unmarked > 0) context.uf('Mark the signage again on {0} replacement photo(s)', [p.unmarked]),
        if (p.measurementAsked && (!p.measurementSaved || measurementDirty)) context.ui('Save the corrected measurement'),
      ];

  @override
  Widget build(BuildContext context) {
    final c = context.watch<AppController>();
    final targets = c.correctionOf(widget.shopId, widget.unitKey);
    final ms = [for (final t in targets) if (t.isMeasurement) t];
    final hasPhotos = targets.any((t) => t.photos.isNotEmpty);
    if (targets.isEmpty) return const SizedBox.shrink();
    if (widget.place == CorrectionPlace.boardDetails && ms.isEmpty) return const SizedBox.shrink();
    if (widget.place == CorrectionPlace.sitePhotos && !hasPhotos) return const SizedBox.shrink();
    final p = c.correctionProgressOf(widget.shopId, widget.unitKey);
    final unitId = targets.first.unitId;
    final who = [if ((widget.boardTitle ?? '').trim().isNotEmpty) widget.boardTitle!.trim(), if (unitId.isNotEmpty) unitId].join(' · ');
    final deco = BoxDecoration(color: AdinnColors.red.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(10), border: Border.all(color: AdinnColors.red.withValues(alpha: 0.4)));

    if (widget.place == CorrectionPlace.sitePhotos) {
      // Measurement + photo rework: Board Details only saves and goes Next; the one Submit Rework per board is here, at the photos.
      const sendHere = true;
      final left = _left(context, p, measurementDirty: false);
      return Container(
        key: Key('board_correction_photos_${widget.unitKey}'),
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(10),
        decoration: deco,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.uf('Rework Required — {0} of {1} rejected photo(s) replaced', [p.replaced, p.photos]), key: Key('corr_photo_progress_${widget.unitKey}'), style: const TextStyle(fontWeight: FontWeight.w700, color: AdinnColors.red)),
          if (who.isNotEmpty) Text(who, style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
          for (final l in left) Text('• $l', style: const TextStyle(fontSize: 12.5)),
          const SizedBox(height: 6),
          if (sendHere)
            FilledButton.icon(
              key: const Key('board_submit_rework'),
              style: FilledButton.styleFrom(backgroundColor: AdinnColors.red),
              onPressed: _busy || !p.complete ? null : () => _submit(c),
              icon: const Icon(Icons.send_outlined),
              label: Text(context.ui('Submit Rework')),
            )
          else
            Text(context.ui('Submit Rework from Board Details when every item of this board is done.'), key: const Key('corr_submit_in_details'), style: const TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic)),
        ]),
      );
    }

    // Board Details: Measurement Fix Only.
    final seed = '${widget.unitKey}:${ms.map((t) => t.reworkId).join(',')}';
    if (_seededFor != seed) {
      _seededFor = seed;
      final src = ms.map((t) => t.draftMeasurement).nonNulls.firstOrNull ?? ms.first.measurement ?? const {};
      _w.text = _num(src['width']);
      _h.text = _num(src['height']);
    }
    final current = ms.first.measurement ?? const {};
    final unitName = (current['unit'] ?? 'FT').toString().toLowerCase();
    final dirty = _dirty(ms);
    final needSave = !p.measurementSaved || dirty;
    final canSend = !needSave && p.complete;
    final left = _left(context, p, measurementDirty: dirty);
    Widget field(String key, String label, TextEditingController ctl) => Expanded(
          child: TextField(
            key: Key(key),
            controller: ctl,
            enabled: !_busy,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))],
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: context.ui(label), suffixText: unitName),
          ),
        );
    Widget locked(String label, Object? v) => Expanded(
          child: InputDecorator(
            decoration: InputDecoration(labelText: context.ui(label), enabled: false, suffixIcon: const Icon(Icons.lock_outline, size: 16)),
            child: Text('${_num(v)} $unitName'),
          ),
        );
    return Container(
      key: Key('board_correction_${widget.unitKey}'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(10),
      decoration: deco,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(context.ui('Measurement Fix Only'), style: const TextStyle(fontWeight: FontWeight.w800, color: AdinnColors.red)),
        if (who.isNotEmpty) Text(who, key: Key('corr_board_${widget.unitKey}'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
        const SizedBox(height: 8),
        Row(children: [
          if (_allows(ms, 'width')) field('corr_width', 'Corrected width', _w) else locked('Width', current['width']),
          const SizedBox(width: 8),
          if (_allows(ms, 'height')) field('corr_height', 'Corrected height', _h) else locked('Height', current['height']),
        ]),
        const SizedBox(height: 6),
        if (p.measurementSaved && !dirty) Text(context.ui('Correction saved on the server. Rework is still required until you submit.'), key: const Key('corr_saved_note'), style: const TextStyle(fontSize: 12, color: AdinnColors.success)),
        for (final l in left) Text('• $l', style: const TextStyle(fontSize: 12.5)),
        const SizedBox(height: 6),
        if (canSend && !hasPhotos)
          FilledButton.icon(
            key: const Key('board_submit_rework'),
            style: FilledButton.styleFrom(backgroundColor: AdinnColors.red),
            onPressed: _busy ? null : () => _submit(c),
            icon: const Icon(Icons.send_outlined),
            label: Text(context.ui('Submit Rework')),
          )
        else
          FilledButton.icon(
            key: const Key('corr_save_measure'),
            onPressed: _busy || !needSave ? null : () => _save(c, ms),
            icon: const Icon(Icons.save_outlined),
            label: Text(context.ui('Save Correction')),
          ),
        if (hasPhotos)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(context.ui('This board also has rejected photos: save this correction, then tap Next to replace them and Submit Rework.'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
          ),
      ]),
    );
  }
}
