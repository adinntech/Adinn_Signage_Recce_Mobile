# 11. Per-board workflow, Milestone 1 (2026-11-24)

Flow now: Shop > Boards tab > **Add boards** > Media type > Quantity > Measurements (same or different sizes) > boards saved > Photos tab (seven photos per board) > Installation > Save / Submit.

Milestone 2 (photo and measurement rework, multi-select rejection) and Milestone 3 (OPS/CS approval, communication, regression) are NOT started.

## 1. What was found before building

| Question | Answer |
|---|---|
| Does the database support one id per physical board? | Yes. `RecceSubmission.mediaItems[]` already has `key` (max 20 characters, unique in the shop). Until now one item could stand for several boards (`quantity` above 1). Milestone 1 makes **one item = one physical board**. |
| Is `boardItemId` a new field? | No. `mediaItems[].key` IS the permanent board id and a photo's `mediaKey` points at it. Nothing was renamed (the prompt asks for no rename). |
| Photo categories | `PHOTO_CATEGORIES` already holds `SHOP_FRONT, NAME_BOARD, LEFT_SIDE, RIGHT_SIDE, MEASUREMENT, ..., SIDE_VIEW, LONG_SHOT, ANNOTATED_VIEW, LOCATION_VIEW, ACCESS_PATH`. **No enum change.** FRONT_VIEW = `SHOP_FRONT`, LEFT_VIEW = `LEFT_SIDE`, RIGHT_VIEW = `RIGHT_SIDE`. |
| Review order OPS / CS | Config `sequential` already defaults to `false` (both stages decide at the same time, since 2026-11-23). Untouched. |
| Is the "mediaKey" photo rule per board? | Yes. Server `missingFor`: a photo satisfies a board if its `mediaKey` is that board's key or empty. The phone now always sends the board key. |

## 2. New backend fields (backward compatible, no migration)

`mediaItems[]` gets two OPTIONAL fields:

| Field | Type | Rule |
|---|---|---|
| `mediaType` | string, max 30 | Short name of the media type as the person saw it ("GSB", "ACP 2D", "Standee 1S"). |
| `seq` | integer 1 to 99 | Number among boards of the same media type. GSB seq 1 = **GSB-01**. |

- A board without them (made before 2026-11-24) is shown by its name and keeps working, including `quantity` above 1. No record is rewritten.
- Responses add `label` ("GSB-01", or the name for an older line), `mediaType` and `seq` (null on older lines).
- Mongo: `recceReview.model.ts` `mediaItemSchema`. No new collection, no new file category, so `PROJECT_OWNED` / the project cascade need no change.

## 3. API contracts (all under `/api/v1`, bearer token)

Roles for all four: the recce login the shop is assigned to (vendor login or in-house recce login). `GET .../shops/:siteId` and the others only ever see the person's own shops (another person's shop is 404).

### 3.1 `PUT /recce/shops/:siteId/draft` (changed: accepts `mediaType`, `seq`)

Request (the three boards of the test):
```json
{
  "mediaItems": [
    { "key": "b1", "name": "GSB Board (Glow Sign Board)", "mediaType": "GSB", "seq": 1, "quantity": 1, "width": 6, "height": 4, "unit": "FT" },
    { "key": "b2", "name": "GSB Board (Glow Sign Board)", "mediaType": "GSB", "seq": 2, "quantity": 1, "width": 8, "height": 4, "unit": "FT" },
    { "key": "b3", "name": "Clear Acrylic", "mediaType": "Acrylic", "seq": 1, "quantity": 1, "width": 3, "height": 2, "unit": "FT" }
  ]
}
```
Response `200`, `data.mediaItems` (real output of `tests/recce-boards.test.ts`; the rest of `data` is the usual shop detail):
```json
[
  { "key": "b1", "name": "GSB Board (Glow Sign Board)", "mediaType": "GSB", "seq": 1, "label": "GSB-01", "quantity": 1, "width": 6, "height": 4, "unit": "FT",
    "notes": "", "sided": null, "condition": null, "position": "", "installationNotes": "", "required": ["SHOP_FRONT", "NAME_BOARD"] },
  { "key": "b2", "mediaType": "GSB", "seq": 2, "label": "GSB-02", "width": 8, "height": 4, "...": "..." },
  { "key": "b3", "mediaType": "Acrylic", "seq": 1, "label": "Acrylic-01", "width": 3, "height": 2, "...": "..." }
]
```
Validation: 1 to 12 items; `key` letters, digits, `_`, `-`, 1 to 20 characters; no two equal keys; no two boards with the same `mediaType` + `seq` (case-insensitive); a board that has live photos cannot be dropped. `required` is read-only (what the server needs for the board).

Errors (real):
```json
{ "success": false, "error": { "code": "BAD_REQUEST", "message": "Two boards have the same number" } }          // 400
{ "success": false, "error": { "code": "BAD_REQUEST", "message": "Each media type needs its own key" } }       // 400
{ "success": false, "error": { "code": "CONFLICT", "message": "A media type that has photos cannot be removed. Delete or move its photos first." } }  // 409
```

### 3.2 `POST /recce/shops/:siteId/photos` (unchanged contract; the phone now sends the board key as `mediaKey`)

`multipart/form-data`: `photos` (file, any picture format, see doc 03) and `meta` (JSON array, one object per file):
```json
[{ "clientId": "c1732170000000123456", "category": "LEFT_SIDE", "mediaKey": "b2", "capturedAt": "2026-11-24T04:30:46.937Z",
   "lat": 9.9, "lng": 78.1, "gpsAccuracy": 8.2, "width": 1600, "height": 1200, "source": "LIVE_CAMERA", "device": "android / Adinn Recce 1.0" }]
```
Response `201`, `data.photos[]` (real, trimmed):
```json
{ "id": "6b0512f75737a6cec5c08c04", "category": "SHOP_FRONT", "mediaKey": "b1", "state": "DRAFT", "version": null,
  "capturedAt": "2026-11-24T04:30:46.937Z", "uploadedAt": "2026-11-24T04:30:46.993Z", "uploadedBy": "VA",
  "lat": 9.9, "lng": 78.1, "gpsAccuracy": null, "replaces": null, "review": { "status": "PENDING", "openRework": null }, "url": "<signed url>" }
```
Validation: `mediaKey` must be a board key of this shop (else 400 `Unknown media type for a photo`); same `clientId` twice stores once. The same picture for another angle (another `clientId`) is accepted: since 2026-11-24 the server no longer compares picture content (section 6c).

### 3.3 `GET /recce/shops/:siteId`

`mediaItems[]` as in 3.1. `progress.missing[]` names the board (real):
```json
{ "mediaKey": "b2", "mediaName": "GSB Board (Glow Sign Board)", "category": "SHOP_FRONT", "label": "Full Shop Front View" }
```
With the default configuration the server asks every board for `SHOP_FRONT` and `NAME_BOARD`. The phone asks for the seven photos below on top.

### 3.4 `POST /recce/shops/:siteId/submit` and `GET .../versions`

Unchanged. Version snapshots copy `mediaItems` (now with `mediaType`, `seq`), so V1 keeps GSB-01 as it was.

## 4. Mobile

| Rule | Where |
|---|---|
| One media type selector, the old card design | `features/board/media_type_grid.dart` (`MediaTypeGrid`), used by the old board editor AND "Add boards" |
| Add boards: type, quantity, same or different sizes, per-board size boxes named GSB-01, GSB-02 ... | `live_recce/presentation/add_boards_screen.dart` |
| Boards are saved the moment they are added (photos need a saved board) and a refused save changes nothing | `ShopDetailController.addBoardsOfType` |
| Numbered board: type fixed, no quantity box; a board with photos cannot be removed | `boards_tab.dart`, `boardHasPhotos` |
| Photos tab: one section per board, header "GSB-01 6 x 4 ft  3 / 8", seven tiles plus server extras (NAME_BOARD) | `photos_tab.dart`, `boardPhotoCategories`, `extraTilesFor` |
| Seven photos: Front view, Left angle, Right angle, Back view, Close-up, Long shot, Surroundings (renamed 2026-12-02, see section 8; first built as Front View, Left View, Right View, Long Shot, Annotated View, Location View, Access Path) | `recce_models.dart` `boardPhotoCategories` |
| Submit check names the board ("GSB-02: Front view photo is missing"); one board keeps the short text | `submit_validator.dart` |
| Files list shows "GSB-02 · Front view" when the shop has more than one board | `photos_tab.dart` |
| Testing checkbox now fills every empty place of EVERY board | `queueFirstPhotoForAll`, `photoSlots` |

Web review workspace (display only): "Media types" lists GSB-01 / GSB-02 with their own sizes, and each photo thumbnail carries its board number when the shop has more than one board (`components/recce-review/workspace.tsx`, `lib/api/recceReview.ts` `boardLabel`).

## 5. Files changed

Backend: `recceReview.model.ts`, `recceReview.field.ts`, `recceReview.common.ts`, `recceReview.versions.ts`; tests `recce-boards.test.ts` (new).
Mobile: `board/media_type_grid.dart` (new), `board/board_editor_screen.dart` (uses it), `live_recce/presentation/add_boards_screen.dart` (new), `boards_tab.dart`, `photos_tab.dart`; `live_recce/data/recce_models.dart`, `recce_controllers.dart`, `recce_api.dart`, `submit_validator.dart`; tests `live_recce_boards_test.dart` (new), `live_recce_test.dart`, `live_recce_fix_test.dart`, `live_recce_m2_test.dart` (six photos became seven).
Web: `lib/api/recceReview.ts`, `components/recce-review/workspace.tsx`.
Env: none added in this milestone.

## 6. Tests

- Backend: 137 pass across the recce, files and cascade suites (new: board numbers, same key or number refused, photo tied to one board, older line still works, board with photos kept).
- Mobile: 21 new tests pass (identity, numbering, per-board validator, Add boards controller and screen). `flutter analyze` clean for `lib/features/live_recce`, `lib/features/board` and the touched tests.
- Web: `tsc` and `eslint` clean for the two touched files.
- Failing before and after, not touched here: `live_recce_m3_test.dart` (6: chat tab, dashboard, shop five tabs) and `photo_shrink_test.dart` (2).

## 6a. Guided flow addendum (2026-11-24, mobile only, no backend change)

Reason: the earlier board editor moved on by itself after every choice (media type > installation > ...); the live Boards tab showed a plain "Board type" dropdown and the person had to find the next tab alone.

| Change | Where |
|---|---|
| Boards tab: an older line (no number) picks its type on the same 13 media type cards in a sheet. No dropdown, no free "Type name" text. A single line becomes `GSB-01` style; a line with quantity above 1 only takes the name; a numbered board keeps its type. | `boards_tab.dart` `_pickType`, `ShopDetailController.changeBoardType` |
| After "Add boards" saves, the screen opens the Photos tab. | `BoardsTab.onBoardsAdded` |
| **Board by board (changed the same day, after the first version above).** With several boards the Photos tab opens only the board being photographed; the others are one line each ("GSB-01 6 x 4 ft  7 / 7", tap to open). When the last photo place of that board is filled (stored, or taken and uploading) the screen waits 0.9 s and opens the next board that still lacks photos ("GSB-01 photos done. Next: GSB-02."). When every board has its photos it asks "Is there another board in this shop?": **Add another board** (media type cards, size, then that board's photos) or **No more boards. Continue** (Install, else Review). Each board is announced once. Only while the person is on the Photos tab, only on the change to done (opening a finished shop moves nothing), never during rework (rework and locked shops show every board open). Add boards makes its first new board the open one. | `live_shop_screen.dart` `_watchSteps`, `_boardPhotosFinished`, `_askWhatNext`; `photos_tab.dart` `_closedBoard`; `ShopDetailController.boardPhotosDone`, `firstBoardWithoutPhotos`, `photoBoard`, `focusBoard` |
| Install tab ends with "Continue to Review" (blocked, naming the open questions, until the five required answers are given). It does NOT jump away by itself, because electrical access, height, restrictions and notes sit below the five questions. | `installation_tab.dart` `onNext` |
| A shop with no board opens on Boards (photos need a board). Photos tab with no board shows "Add the boards first" and a button. | `_landOnFirstStep`, `PhotosTab.onAddBoards` |
| Step rules: Boards done = at least one board, each with type and size. Photos done = all seven places of every saved board (plus server extras). Install done = the five required answers, valid height. | `boardsDone`, `photosDone`, `installDone` |

Also fixed: the Photos tab testing checkbox sat in a coloured box without its own Material (Flutter asserted in debug builds and in tests).

### 6d. Boards first, small fixes (2026-11-24, same day)

| Change | Where |
|---|---|
| **Tab order is now Boards, Photos, Install, Review, Chat** (it was Photos first, so the work ran against the tab order). `ShopTab.boards = 0`, `photos = 1`. | `live_shop_screen.dart` `ShopTab`, tab labels, `TabBarView` |
| A shop opens on the step the person is at: no board or a board without size = Boards; photos missing = Photos; installation not answered = Install; everything done = Review. A locked shop or one in rework opens on Photos (flagged photos). A tab asked for (a notification about a message or a review) stays. `LiveShopScreen.initialTab` and `openShop(tab:)` are now nullable (null = decide). | `_landOnFirstStep` |
| "photos complete / another board?" sheet overflowed by 21 px in a small window (it was a plain column in a sheet limited to 9/16 of the height). It scrolls and may use the full height. The "Complete these before submitting" sheet got the same treatment (several boards make it long). | `_askWhatNext`, `_submit` |
| Splash logo appeared late: the picture was loaded when first drawn. `main()` now waits (at most 2 s) for `preloadAdinnLogo()`, so the splash has it in its first frame; the logo box has the logo's own shape (125 x 47) from the start and fades in only if it had to load. | `main.dart`, `common_widgets.dart` |

Tests: five shop-screen tests (tab order, landing on Photos / Install / Review, a requested tab stays, small-window sheet; the small-window test was checked to fail with the old plain-column sheet) and the preload test in `adinn_logo_test.dart`.

### 6c. Same picture for other angles, and folding every board (2026-11-24)

Why it was refused before: the first version of the photo upload (2026-11-23) refused identical picture content twice in one shop, on purpose, so one picture could not stand as proof for two different angles. The product owner asked for it to be allowed ("one good view serves other angles"), so the rule is gone.

| Change | Where |
|---|---|
| Backend: no content comparison on upload. Only a retry of the same upload (same `clientId`) is stored once. `ALLOW_DUPLICATE_RECCE_PHOTOS` and `env.allowDuplicateRecce` deleted from `env.ts`, `.env.example`, `.env.development.example`, `.env.development`. | `recceReview.field.ts` `uploadPhotos` |
| Backend: per-shop photo limit default 40 > **100** (each board has seven photos and a shop may hold 12 boards; 40 allowed only five boards). **The stored configuration in the database keeps its old value** (40 on an existing system): change `maxPhotos` once in the recce review settings (`PUT /api/v1/recce/config`, 100 is the largest accepted). Copies for other angles count as photos too. | `recceReview.model.ts` |
| Phone: the photo preview (Use photo / Retake) has "Use this photo for other angles too". It opens one chip per EMPTY angle of the same board (nothing ticked by default, Select all / Clear). "Use for 3 angles" saves the picture for this angle and the two ticked ones, each copy with its own file and upload id and the same location and time. Not offered when no other angle of the board is empty, nor when retaking or replacing a photo. | `capture_flow.dart` `_PhotoPreview`, `CapturedPhoto.alsoFor`; `photos_tab.dart` `_capture`, `_emptyAnglesOf`; `queueFirstPhotoForAll` |
| Phone: with several boards the open board's own line folds it too (every board one line); a tap on a line opens that board. A single board has nothing to fold. | `photos_tab.dart` `_BoardPhotoHeader.onToggle`; `ShopDetailController.closePhotoBoards` |

Tests: backend `recce-one-document` (same picture for three angles, a retry stored once), `recce-review` (same), `recce-photo-types`; phone `live_recce_same_photo_test.dart` (7) and the fold test in `live_recce_m3_test.dart`.

### 6b. Original Adinn logo on the phone (2026-11-24)

The phone drew its own imitation (a red square with "a" and the text "adinn"). It now shows the website's own artwork.

| What | Where |
|---|---|
| Full logo = the website sidebar file `signage_web/public/Images/Adinn_Logo.svg`, rendered to `assets/images/adinn_logo.png` (600 px wide, transparent). The "A" mark = `Adinn_A_Only_Logo.png`, trimmed, `assets/images/adinn_mark.png`. | `pubspec.yaml` `assets: assets/images/` |
| `AdinnLogo(size, light)` draws that image (height 1.45 x size). `light: true` (red header of the older dashboard) puts it on a white rounded plate so its own red and black stay as designed. Used by splash, login, the sign-in pages and the older dashboard. | `core/widgets/common_widgets.dart` |
| Launcher icon: the Flutter default is replaced by the "A" on white (5 sizes) and an adaptive foreground (5 sizes); adaptive background is white. | `android/app/src/main/res/mipmap-*/ic_launcher.png`, `ic_launcher_foreground.png`, `mipmap-anydpi-v26/ic_launcher.xml`, `values/ic_launcher_background.xml` |
| If the website logo changes: render it again with the same sizes (the one-off script was `make-logos.cjs`: sharp over the two website files). | |

iOS, web and desktop icons are not changed (the phones in use are Android). The launcher icon only changes after a fresh install or rebuild (`flutter run` again), not on hot reload.

Tests: `live_recce_guided_flow_test.dart` (12, new) and four screen tests in `live_recce_m3_test.dart` group "shop screen". Still failing, not from this change: `live_recce_m3_test.dart` six (chat bubble card border at `chat_bubbles.dart:114` "borderRadius needs uniform border colours", chat attach and references, dashboard), `photo_shrink_test.dart` two.

## 7. Decisions for Milestone 2 and 3

1. **Reject one photo of one board.** The data already supports it: a rework item `REPLACE_PHOTO` carries `photo` (the photo id) and `mediaKey` (the board). Web review currently sends `mediaKey: w.mediaItems[0]` for "more photos" requests, which is wrong with several boards; that is fixed in Milestone 2.
2. **Measurement rework per board.** `FIX_MEASUREMENT` items already carry `mediaKey`. Old and new values are in the version snapshots (`mediaItems` of V1 and V2); a field-level change log (`fieldChanged / oldValue / newValue`) is the Milestone 2 addition.
3. **OPS and CS together.** Already the default (`sequential: false`). Say if the business wants sequential again; it is one config value.
4. **Older boards with quantity above 1** are left as they are. A one-time split into numbered boards is possible but would change shops already under review, so it is not done without your approval.
5. The server only requires `SHOP_FRONT` and `NAME_BOARD` per board; the seven-photo rule is enforced on the phone (same as the six-photo rule before). Moving it into the server configuration (`requiredPhotos`) is a one-time admin change if you want web reviewers to see the same rule.

## 8. The seven photo types per board, new names (2026-12-02)

The seven places of every board are now exactly: **1 Front view, 2 Left angle, 3 Right angle, 4 Back view, 5 Close-up, 6 Long shot, 7 Surroundings**. Before, the phone asked for Front View, Left View, Right View, Long Shot, Annotated View, Location View and Access Path, and the server had no category for Back view, Close-up or Surroundings.

Server (done, additive, no data migration; full table in `docs/16-recce-photo-review-workflow.md`):

| Place | Category key | Label returned in `categories` |
|---|---|---|
| 1 | `SHOP_FRONT` | Front view |
| 2 | `LEFT_SIDE` | Left angle |
| 3 | `RIGHT_SIDE` | Right angle |
| 4 | `BACK_VIEW` (new) | Back view |
| 5 | `CLOSE_UP` (new) | Close-up |
| 6 | `LONG_SHOT` | Long shot |
| 7 | `SURROUNDINGS` (new) | Surroundings |

* The labels are the strings of `SignageCatalog.photoLabels` (same spelling and case), so the Tamil entries in `ta_ui.dart` and `viewForAngleLabel` keep working. The local label wins for every key the phone knows; the server name is used only for other keys.
* The older categories are not removed or renamed: `SIDE_VIEW`, `ANNOTATED_VIEW`, `LOCATION_VIEW`, `ACCESS_PATH`, `NAME_BOARD`, `MEASUREMENT` and the rest keep their labels, so old photos, versions, reviews, marks and rework items still display. They are simply no longer part of the seven.
* `RecceConfig.requiredPhotos` is unchanged (default `SHOP_FRONT` + `NAME_BOARD`), so `NAME_BOARD` stays a server-required extra tile exactly as before. The server still enforces nothing beyond that config; the seven are checked on the phone (see decision 5 in section 7 for moving them into the config).
* **Older boards (grandfather rule on the phone):** a board that already has SUBMITTED photos and none of them under `BACK_VIEW`, `CLOSE_UP` or `SURROUNDINGS` keeps being checked against the earlier seven (Front, Left, Right, Long shot, Annotated View, Location View, Access Path), so a rework resubmit is not blocked by three photos nobody asked for. This is decided only from stored submitted photos; a draft photo never changes the list. Every new board, and every shop that has not been submitted yet (version 0), uses the new seven. One function decides the list and the Photos tab, the submit check, the extra tiles and the angle picker all use it.
* **Deploy order: backend first, then the phone.** A phone build that sends `BACK_VIEW`, `CLOSE_UP` or `SURROUNDINGS` to a backend without them gets 422, and its saved upload queue keeps the category.

Phone (done 2026-12-02, no server call or schema change on the phone side):

| What | Where |
|---|---|
| The seven places: `boardPhotoCategories` (new) and `legacyBoardPhotoCategories` (the earlier seven, kept for the grandfather rule and as label source); `requiredPhotoCategories` (the old six) is now only a label source. `localPhotoLabel(key)` knows all three lists; `isRenderCategory(key)` names `DRAWING_2D` / `VIEW_3D`. | `live_recce/data/recce_models.dart` |
| **One list per board:** `ShopDetail.photoCategoriesFor(BoardItem)` applies the grandfather rule above. It looks only at the board's OWN stored photos (`mediaKey` = the board's key, not removed, not a draft, not 2D / 3D; a superseded photo still counts as submitted), so a new board added during rework always gets the new seven, and an old photo without a board key (taken before 2026-11-23) does not move any board to the earlier seven. | `recce_models.dart` |
| Everything reads that one list: capture tiles (`PhotosTab._tilesOf`), upload places (`ShopDetailController.photoSlotsOf`), extra server-required tiles (`extraTilesFor`, `extraPhotoSlots`), submit check (`validateForSubmit(photoCategoriesFor:)`, default = the new seven so older callers compile) and the angle picker (`LiveShopBridge.photoAngles`). A server-required category that is one of the board's own places (Front view, or `NAME_BOARD` when the config asks for it) shows once. | `photos_tab.dart`, `recce_controllers.dart`, `submit_validator.dart`, `bridge/live_shop_bridge.dart` |
| **One label rule:** `ShopDetail.categoryLabel(key)` (the phone's own name wins for every key it knows, then the server name, then the key in words). The bridge (picker, photo cards, PDF caption), chat chips and the rework alert use it, and the submit lines read the same names, so a picked angle is the angle stored and shown. `_freeSlot` still matches the exact label first (also the server's own name for a place, such as "Full Shop Front View" from an older build) and still falls back to the first free place: a photo is never dropped. | `recce_models.dart`, `live_shop_bridge.dart`, `rework_alert.dart` |
| **Display order** of a board's server photos in the bridge (and so the PDF source): Front view, Left angle, Right angle, Back view, Close-up, Long shot, Surroundings, then every other category in the order the server sent them, then photos still uploading. Stable; `SitePhoto.id` (`clientId ?? id`) never changes, because local markings are copied by id. 2D / 3D pictures are not listed as site photos. | `live_shop_bridge.dart` `_orderedServerPhotos`, `board_views_screen.dart` |
| Empty-photo hint "No photos yet. Capture front view, left angle, right angle, back view, close-up, long shot and surroundings." (English and Tamil; the Tamil generator source was changed too). | `photos/photo_section.dart`, `l10n/ta_ui.dart`, `l10n/ta_ui_extra.dart`, `tool/export/ta_ui_map.py` |

Phone tests: new `test/live_photo_types_test.dart` (32: keys and labels, grandfather rule, one label rule, picker, slot matching, order, validator). Old tests that pinned the old names were updated to the new truth with the same intent: `live_recce_boards_test.dart` (seven keys and labels, validator lines "GSB-02: Front view photo is missing"), `live_recce_test.dart` (missing Left angle and Surroundings by name, GPS line names "Long shot"), `live_recce_fix_test.dart` (testing switch now fills Right angle, Back view, Close-up and Surroundings of GSB-01), `live_recce_m2_test.dart`, `live_recce_m3_test.dart` ("Photo: Front view"), `live_board_rework_test.dart` (the alert and sheet show the phone's own name even when the server fixture sends "Front View"), plus comment and fixture wording in `live_recce_same_photo_test.dart`. Server-made labels in fixtures ("Full Shop Front View", "Front View") are left on purpose: they are what an older server sends.

Not part of this change and left as they were: GPS display, the combined PDF, saving per-unit data and annotated photos, the "X of Y complete" count, and the validator lines (English only, no Tamil strings in the live flow).

## 9. Combined PDF for a live shop, photo time and GPS, kept local data (2026-12-02, phone only)

| What | Where |
|---|---|
| **One shop-level rule.** `shopLevelIssues(shop, live:)` is used by the combined PDF (`shopLevelBlockers`) AND the Submit screen (`AppController.shopIssues`), so they never disagree. A live (server) shop does not need the shop contact number (the server never asks for it, the field app cannot save it) and needs a shop GPS only when no photo has a fix. Offline shops are unchanged. `kRecceIncompleteMessage` is unchanged. | `report/shop_level_issues.dart`, `report/report_service.dart`, `state/app_controller.dart` |
| **Honest messages.** Recce Report card: when every media type is complete but the combined PDF is blocked it says "The combined PDF is blocked: <reason>"; when nothing is ready it adds the first open item of the first unfinished board. Combined row of the scope sheet shows "Disabled - <reason>" in that case (the old text stays otherwise). Tamil entries added to `tool/export/ta_ui_map3.py` and `l10n/ta_ui_extra.dart`. | `report/recce_pdf_card.dart` |
| **Photo time and GPS in the PDF.** Each picture entry has a `meta` line "Captured <date time> \| Lat x, Long y (+-n m)" or "Captured <date time> \| GPS: not available" under the caption (also under the "Image not available" placeholder). One shared wording (`photoCapturedText`, `photoGpsText`, `photoMetaLine`) is also used by the full-screen viewer. Every photo tile of a board shows "Captured ..." and "GPS lat, lng" or "No GPS tag". Tamil: fixed words only (`TamilReport.tr`). | `photos/photo_meta.dart`, `report/report_data.dart`, `report/report_pdf.dart`, `photos/photo_section.dart`, `l10n/ta_report.dart` |
| **Real photo size.** `ShopPhoto.fromJson` reads optional `width` / `height`; the bridge uses them (1200x900 only when the server has none), so portrait photos and marking positions are no longer stretched. | `live_recce/data/recce_models.dart`, `bridge/live_shop_bridge.dart` |
| **Picture download.** `readPhotoBytes` has a 30 s timeout and returns null (never throws); `DeviceReportImageLoader` keeps the bytes of the last link so a marked photo is downloaded once; before generating, a live shop re-reads itself when its signed links may have expired (`LiveLinkPhotoRefresh`, optional, other links are skipped); after generating, the card says how many photos could not be loaded (`ReportService.lastMissingPhotos`). | `photos/site_photo_view.dart`, `report/report_service.dart`, `state/live_link.dart`, `report/recce_pdf_card.dart` |
| **Kept on the phone across a save.** `_keepLocalAnswers` also keeps unit placement of units 2..n, voice notes, previews, comparisons, drawing, GSB overrides and LED side, archived answers and `SitePhoto.gsbView`; 2D / 3D pictures are not listed as board photos. `detachLiveShop(link:)` removes the shop only while that link is the registered one (a slow closing screen no longer removes the shop of the screen that replaced it). Leaving the shop with a failed last save now shows a message on the root messenger (leaving is not blocked). | `bridge/live_shop_bridge.dart`, `state/app_controller.dart`, `bridge/live_saran_shop_screen.dart` |

Not done here (next agent): saving the phone-only data on the server so it survives leaving and re-entering the shop. Until then the PDF buttons can still be disabled after re-entry because board completeness (signage marking, checklist, per-unit answers) is computed from that data.

Tests: new `test/live_pdf_gate_test.dart`, `test/report_photo_meta_test.dart`, `test/live_bridge_keep_local_test.dart`.

## 10. Saved on the server and restored when the shop is opened again (2026-12-02, phone half)

Backend contract: `docs/16-recce-photo-review-workflow.md` (`mediaItems[i].details`, limits, 422). This section is only what the phone does with it.

| What | Where |
|---|---|
| **What is saved where.** Server fields as before (`answers` = unit 1 answers, `position` = unit 1 placement, size, installation). Everything else of a board travels in ONE `details {v:1, data}` per board: `base` (quantity, size, unit, media, installation the blob was made against), `sizeMode`, `unitSeq`, `units[]` (id, per-unit size, placement, installation override and details, notes, `siteAnswers` of units 2..n, checklist, electrical, measurements, custom installation), `photos[]` (photo id, real pixel size, annotations, markup, unit ids, GSB view; only photos that carry something) and `extras` (GSB overrides, LED side, archived answers, legacy media code). NOT saved: voice notes, live previews / AR pictures, comparison images, the drawing file (files of this phone). | `bridge/board_details_codec.dart` (`encodeBoardDetails`, `applyBoardDetails`) |
| **Limits are met, never cut silently.** Keys the server refuses are carried as `{"_kv_": [[key, value]]}`, a text over 500 characters as `{"_str_": [parts]}`, a freehand line is thinned to 150 points. What still breaks a limit (over 64 KB per board, 480 KB per request, a list over 300, deeper than 8 levels) is not sent: the rest of the draft is saved and the red banner says "Too much detail on <board>". | `board_details_codec.dart` (`boardDetailsProblem`), `live_shop_bridge.dart` `_copyBoards` |
| **Sending.** `BoardItem.details` / `detailsUpdatedAt` / `detailsDirty`; `toJson(forServer: true)` (used by `RecceApi.saveDraft`) leaves `details` out while it equals what the server last acknowledged (absent = keep stored); other `toJson()` calls (copies, journal, test fakes) carry it. The details signature is part of the bridge's before / after check, so a marking or checklist edit flips `ctrl.dirty` and really saves. Old server (no `details` back) behaves as before. | `recce_models.dart`, `recce_api.dart`, `live_shop_bridge.dart` |
| **Restoring.** `_boardFrom` builds the board from the server fields, then `applyBoardDetails`: unit ids / order / `unitSeq` come back (units are no longer regenerated), per-unit data and photo markings by photo id; per-unit sizes and "different sizes" only while `base` still equals the server's quantity / size / unit, a unit installation override only while the media type is unchanged; a photo whose size the server did not know takes the size it was marked at. Unknown ids / keys are ignored, a damaged blob is ignored, nothing throws. Then the in-memory overlay `_keepLocalAnswers` still wins inside a session. Completeness (`boardIssues`, "1 pending", PDF buttons) is computed from the restored data, so a complete board stays complete after leaving and re-entering. | `board_details_codec.dart`, `live_shop_bridge.dart` |
| **On-device retry journal.** `live_recce_draft_cache_v1:<userId>:<siteId>` in SharedPreferences (same storage and failure rule as the upload queue): all boards with their `details`, written before every draft save, deleted when the server acknowledges it and after submit, cleared on sign out / another person signing in. On open `restoreJournal()` applies it only when the server's newest `details.updatedAt` is not newer than the journal's base (a newer copy from the web or another phone wins and the journal is deleted), then sends it again. Not a second source of truth; no full offline reopen. | `data/live_draft_cache.dart`, `bridge/live_shop_bridge.dart`, `bridge/live_saran_shop_screen.dart`, `data/live_services.dart` |
| **Input limits** so a draft is not refused as a whole: board name 80, note 500, unit placement 120, text answer 300 (`maxBoardNameLength`, `maxNoteLength`, `maxPlacementLength`, `maxTextAnswerLength`, `lengthFormat()`); the bridge also cuts older over-long notes / placement / text answers to these limits before sending. A failed draft save is shown as a red banner at the top of the shop screen with Retry (not only a small note). | `core/widgets/input_formats.dart`, `features/board/*`, `live_saran_shop_screen.dart` |

Tests: `test/board_details_codec_test.dart` (codec, limits, stale, damaged blobs, `BoardItem`), `test/live_reopen_restore_test.dart` (fill, save, new bridge on a new `AppController`: complete, markings in real pixels; stale quantity / size; old backend; corrupt blob; limits; journal). Pinned and unchanged: `live_media_bridge_test`, `live_bridge_keep_local_test`, `live_pdf_gate_test`, `shown_progress_test`.

Open: the journal is written at the 900 ms save pause, not on every keystroke.

## 11. The marked copy of every photo is stored on the server (2026-12-02, Phase D)

Backend contract (endpoint, limits, replace, clear, cleanup): `docs/16-recce-photo-review-workflow.md`, "Marked copy of a photo". The raw photo and the marked copy are two separate stored files; the original is never changed.

| What | Where |
|---|---|
| **When.** After a save, and after every fresh read of the shop, the bridge looks at each draft photo: the signature of its marks (classic marks + advanced markup, key order and 4 vs 4.0 do not matter) is compared with the last one the server stored (`MarkedCopyOutbox.needs`). Only a changed signature is rendered and sent, so each change goes once. A submitted photo is skipped. | `bridge/live_shop_bridge.dart` (`syncMarkedCopies`) |
| **Render.** `renderMarkedPhotoJpeg`: the photo at its real pixel proportions (long side at most 3000) with board marks, text, arrows, freehand and the advanced markup burned in, JPEG compressed in a background isolate (`jpegOf`, shared with the PDF pictures), then `shrinkPhoto` under the server's 3 MB. A picture that cannot be read is skipped and tried again at the next save. | `survey/photo_render.dart`, `data/photo_shrink.dart` |
| **Outbox.** `MarkedCopyOutbox` (owned by `LiveServices.marked`, handed to `ShopDetailController(marked:)`): at most 2 uploads at once, retry (network / 5xx / 408 / 401 by itself every 30 s, a refusal waits for the person's Retry), saved in SharedPreferences (`live_recce_marked_outbox_v1`) with the picture as a file of the phone so it survives an app restart, cleared on sign out. One job per photo and signature: a newer change replaces a waiting one, a running one finishes first, never two at once for a photo. 404 (photo deleted) and 409 (already submitted) drop the job quietly. | `data/marked_copy_outbox.dart`, `data/live_services.dart`, `data/recce_controllers.dart` |
| **Photo still uploading.** The job waits (state "waiting") and gets the server id when the shop is read after the upload (`bind` by the photo's clientId). A job whose photo left the shop is dropped (`retainOnly`, 2 minute grace for the moment an upload has just finished). | `marked_copy_outbox.dart`, `live_shop_bridge.dart` |
| **Clear.** When every mark of a photo is removed, an empty `annotations` list with no picture is sent and the server removes the marked copy. Only when the person edited (the run follows a save), the photo was seen with marks in this visit, and this phone stored a marked copy before; a shop read that merely shows no marks never deletes one. A marked copy the server already holds with no record on this phone is adopted, not sent again. | `live_shop_bridge.dart`, `marked_copy_outbox.dart` (`adopt`, `needs`) |
| **Screens.** The bridge still shows the ORIGINAL url with the vector marks over it (never `editedUrl`, or the marks would be drawn twice). The Photos list row uses `AppFileRow` states: waiting / uploading (progress bar) / failed with Retry, subtitle "Marked copy"; a stored copy shows a "Marked" tag. | `presentation/photos_tab.dart`, `live_shop_bridge.dart` |
| **Web.** Reviewer pages already show `editedUrl ?? url` (workspace, board review, header, resubmitted); nothing changed. The PDF "Annotated" picture is still rendered locally. | `components/recce-review/*` |

Tests: `test/marked_copy_outbox_test.dart` (upload, dedupe, wait for the server id, replace and order, A-B-A, 2 parallel, clear, retry / refusal / 401 / 404 / 409, restart), `test/marked_copy_bridge_test.dart` (marks to the server photo id, original stays on screen, once per change, clear, adopt, still uploading, failed + Retry, submitted photo, render failure), `test/marked_copy_render_test.dart` (real size, mark pixels, portrait, shrink under 3 MB).

Open: phone and live-server run (a marked photo in Spaces, then removed); a very large photo is rendered at most 3000 px on the long side.
