# Live GPS tracking: physical-device checklist

Run on a real Android phone (an emulator does not prove background GPS). Note the phone model, Android version and OEM battery mode.
Record PASS / FAIL / NOT RUN with time stamps. The office checks use the WebApp "Recce Sessions" tab and "Track".

| # | Step | Expected |
|---|------|----------|
| 1 | Start Project A (GPS on) | Started, timer runs, "Live Tracking ON"; Android asks for notifications once (13+) |
| 2 | Start Project B | Still ONE ongoing "Adinn Recce: project in progress" notification |
| 3 | Check the notification shade | Exactly one tracking notification |
| 4 | Wait 30-40 min with the app open | 3+ points per project in Track > Route & Travel (about every 10 min; not exact) |
| 5 | Lock the screen 30 min | Points keep arriving (note gaps; OEM dependent) |
| 6 | Minimise the app 30 min | Points keep arriving |
| 7 | Swipe the app from recents | Note whether the notification and points continue (known risk, see limitations) |
| 8 | Turn internet off 30 min | Status shows "N location point(s) waiting to sync" |
| 9 | Kill + reopen the app while offline | The waiting count is still there (file queue) |
| 10 | Internet back on | Count drops to 0; web route shows the offline points marked "Late (offline)" |
| 11 | Turn GPS off for 16+ min | Web: session "Interrupted" + one alert; office users notified |
| 12 | Phone bell | ONE "Location Not Updated" listing both project codes |
| 13 | Tap it | Tracking status screen opens with "Location (GPS) is turned off on this phone" |
| 14 | Enable Location -> back to app | Status recovers to "Live Tracking ON"; web alert resolves after the next fresh point |
| 15 | End Project A (GPS on) | A ended with End location; B keeps tracking (notification stays) |
| 16 | Check B in web | New points still added to B only |
| 17 | Profile > Sign out | "Cannot Logout" with B's code; still signed in |
| 18 | Try sign out from a second phone / web token | Server refuses (409), token still valid |
| 19 | End Project B | Tracking notification disappears |
| 20 | Wait 15 min | No new points for A or B |
| 21 | Sign out | Allowed |
| 22 | Start a project, turn GPS off, End | End succeeds; web shows "Location not available (GPS was off)" |
| 23 | Ops: Force End from web with a reason | Phone shows the project ended after the next sync; tracking stops; not Completed |
| 24 | Restart the app / reboot the phone with a started project | After opening the app tracking resumes for the started project; nothing new is started |
| 25 | Settings > Force stop during a session | Tracking stops; web shows Interrupted after 15 min; resumes only when the app is opened |
| 26 | Web: filter by person / date, Export Excel | Table, summary and Excel rows / durations agree |
| 27 | Sign in as another person on the same phone with points waiting | The other person's points are not sent; they upload when the first person signs in again |
| 28 | Open a shop 10 min, background 3 min, back, close | Web Shop Visits: opened / exited times, interaction ~10 min plus the time after return |

## Native foreground service, recents removal and push (added 2026-12-12) — ALL NOT RUN until done on a physical phone

Before testing: install the debug APK, allow Location "While using the app" and Notifications. Do not grant "Allow all the time" (the app never asks).

| # | Test | Expected |
|---|---|---|
| A | Start a project, minimise the app, lock the screen 30 min | Ongoing "Adinn Recce: project in progress" notification stays; a point about every 10 min reaches Live Tracking on the web |
| B | Start two projects, End one | Service and notification stay; points carry both session ids before the End and only the remaining one after |
| C | Start a project, swipe the app away from recents | Notification stays, points continue (the web shows TRACKING). If the phone maker kills it: web shows INTERRUPTED, open the app to resume. Record the phone model |
| D | Turn GPS off while a session is active, wait 15+ min | One "Location Not Updated" notification (Open App / Enable Location); tapping opens the Tracking status screen with the GPS cause; turning GPS on and Try again resumes, no new session |
| E | Same as D with the app removed from recents | The local notification is posted by the native service; tap opens the app on the status screen after sign in state loads |
| F | Phone offline 30 min, then online | Queued points upload with their original capture times; the alert is not cleared by the old points |
| G | Server push (needs Firebase config on the server and `google-services.json` in the app) | Web-side alert creates one push per episode; FCM "accepted" is only provider acceptance — confirm on the phone it was shown, also with the app closed and with the phone offline (no push can arrive offline) |
| H | Notification permission denied (Android 13+) | Tracking still works; no visible notification; the in-app list still shows the alert |
| I | Sign out is refused while a session is active; End all, sign out, sign in as another user | Other user sees none of the first user's points; the first user's queue is still there on their next sign in |

Hand-over files (native -> Flutter) live in the app's private files folder under `tracking_native/` (one file per person); they are deleted only after Flutter confirms they are saved in its own queue.

## Background upload and completion lock (added 2026-12-12) — NOT RUN until done on a phone

| # | Test | Expected |
|---|---|---|
| J | Start, remove the app from recents, wait 10-20 min, watch the web Live View | New points arrive WITHOUT opening the app (service uploads with its grant) |
| K | Same, turn mobile data off 30 min, then on (app still closed) | Points saved on the phone; when internet returns they upload by themselves with original capture times; "Location Not Sent" notification after 15 min offline |
| L | Sign out on the web/admin side or deactivate the account while tracking | Service stops on its next upload (403/401); points stay on the phone |
| M | Submit every shop, press End | Refused; Complete & End shown; after Complete & End, Start stays locked after app restart / re-login / another phone |
| N | Assign a new shop or send rework | Start is available again; after resubmission + Complete & End it locks again |
| O | FCM: let a session go 15+ min without GPS with the app closed | Push "Location Not Updated" arrives on the phone (only proof of delivery is seeing it on the phone) |

