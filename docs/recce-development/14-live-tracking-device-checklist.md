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
