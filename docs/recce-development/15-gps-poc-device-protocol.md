# 15 - GPS proof of concept: device test protocol (Phase 2, test only)

Status: the state machine is proven by JVM unit tests only. **No physical-device result exists yet.** Every row below is NOT RUN until
someone fills in the evidence column from a real phone. An emulator is not evidence of background reliability.

## What exists

| Piece | File |
|---|---|
| State machine (pure Kotlin, no Android classes) | `android/app/src/main/kotlin/com/example/signage_recce/tracking/poc/MotionStateMachine.kt` |
| Test-only foreground service + local JSONL logger | `.../tracking/poc/GpsPocService.kt` |
| Service declaration (DEBUG build only, exported for adb) | `android/app/src/debug/AndroidManifest.xml` |
| JVM unit tests (18) | `android/app/src/test/kotlin/com/example/signage_recce/tracking/poc/MotionStateMachineTest.kt` |

Isolation: nothing in production code references the `poc` package. No network code, no tracking grant, no upload, no Dart change.
The service is not declared in the release manifest, so a release APK cannot start it.

## Run

```
# build + install a DEBUG build (flutter run / flutter build apk --debug), then grant what the service needs:
adb shell pm grant com.example.signage_recce android.permission.ACCESS_FINE_LOCATION
adb shell pm grant com.example.signage_recce android.permission.POST_NOTIFICATIONS      # Android 13+
adb shell dumpsys deviceidle whitelist +com.example.signage_recce                       # only for the "battery exempt" runs

# start (defaults: 30 s interval, 50 m threshold, 25 m radius, 120 s confirm)
adb shell am start-foreground-service -n com.example.signage_recce/.tracking.poc.GpsPocService \
  -a com.example.signage_recce.poc.START --ed radius 25 --ed threshold 50 --el intervalMs 30000 --el confirmMs 120000
# mark a ground-truth moment (e.g. "started walking") - used to compute detection latency
adb shell am start-foreground-service -n com.example.signage_recce/.tracking.poc.GpsPocService -a com.example.signage_recce.poc.MARK --es note "started walking"
# stop (writes the summary line)
adb shell am start-service -n com.example.signage_recce/.tracking.poc.GpsPocService -a com.example.signage_recce.poc.STOP
# after a kill / reboot, continue the same log and record the gap:
adb shell am start-foreground-service -n com.example.signage_recce/.tracking.poc.GpsPocService -a com.example.signage_recce.poc.START --ez resume true
# pull the log (debug build only)
adb shell run-as com.example.signage_recce ls files/gps_poc
adb shell run-as com.example.signage_recce cat files/gps_poc/<session>.jsonl > poc.jsonl
```

Never run this against a production account; it uses no account at all.

## Log lines (one JSON object per line)

Every line: `type, pocSession, loggedWallMs, elapsedRealtimeMs, state, monitoring, captureIntervalMs, permission (FINE|COARSE_ONLY|DENIED),
gpsEnabled, networkEnabled, appLifecycle (UI_FOREGROUND|FOREGROUND_SERVICE_ONLY|...|CACHED), batteryPct, powerSave, deviceIdle`.
Types: `session_start` (device + config), `obs` (ORIGINAL lat/lng/accuracy/provider/deviceTs/fixElapsedMs + `callbackDelayMs`,
`sincePreviousObservationMs`, `verdict`, `reason`, `distFromAcceptedM`, `distFromAnchorM`, `transition`), `transition`, `monitoring_applied`,
`provider`, `no_callback` (a callback that did not arrive; nothing is invented), `interruption_detected` (gap + inferred cause),
`heartbeat`, `mark`, `summary` (observations, verdict counts, accuracy buckets, high-accuracy interval median / p90 / max).
`obs` coordinates are exactly as received; the verdict is a separate field, so a rejected or suspect reading is never rewritten.

## Test matrix (fill in per device)

Record per device: model, Android version, battery configuration (optimised / unrestricted), permission, duration, observations,
median / p90 / max interval, accuracy buckets, stationary false positives, movement detection latency, battery % per hour, interruptions.

| # | Test | Procedure | Evidence from the log | Pass criterion | Result |
|---|---|---|---|---|---|
| 1 | Moving, screen ON | walk / drive 20 min, screen on | `summary.highAccuracyIntervals` | p90 <= 45 s | NOT RUN |
| 2 | 50 m movement | walk straight, compare `distFromAcceptedM` | `obs.distFromAcceptedM` | values track real distance | NOT RUN |
| 3 | Stationary 2 min | stand still 5 min, MARK at start | `transition ...STATIONARY_CONFIRMED` elapsed minus candidate start | 120 s +/- 15 s | NOT RUN |
| 4 | Stationary jitter | leave phone on a table indoors 30 min | count of `transition` lines | no repeated flips | NOT RUN |
| 5 | Low-power monitoring | after confirm, read `monitoring_applied` + battery | `monitoring=LOW_POWER`, GPS requests removed | continues, battery lower than HIGH run | NOT RUN |
| 6 | Movement after stationary | MARK, then walk away | `movementFirstEvidenceAtElapsedMs`, `movementDetectedAtElapsedMs` vs MARK | resume 30-60 s | NOT RUN |
| 7 | GPS unavailable | turn location off, then on | `GPS_UNAVAILABLE` -> `RESUMED`, no `obs` while off | no fake coordinates | NOT RUN |
| 8 | Permission revoked / approximate | revoke, or choose Approximate | `PERMISSION_DENIED` reason | correct state, recovers when granted | NOT RUN |
| 9 | Screen locked | lock 20 min while moving | interval stats, `no_callback` | actual figures recorded | NOT RUN |
| 10 | App background / other screens | use other apps, rotate (Activity recreation) | `appLifecycle`, intervals | actual figures recorded | NOT RUN |
| 11 | Doze / battery saver | `adb shell dumpsys deviceidle force-idle`, enable saver | `deviceIdle`, `powerSave`, `no_callback` | deviations documented | NOT RUN |
| 12 | Internet off | airplane mode with GPS on | log continues | experiment independent of network | NOT RUN |
| 13 | Process killed / swipe | `am kill`, swipe from recents | `interruption_detected` after next start | gap recorded, no invented points | NOT RUN |
| 14 | Force Stop | Settings > Force stop | service does not return by itself | no false claim of continuity | NOT RUN |
| 15 | Reboot | reboot, then START `--ez resume true` | cause `DEVICE_REBOOTED` | documented (no boot receiver) | NOT RUN |
| 16 | OEM battery optimisation | Xiaomi / Samsung / Oppo / Vivo defaults | intervals, kill frequency | per-OEM matrix | NOT RUN |

Android versions to cover: 10, 11, 12, 13, 14, 15+. Platform changes to note: 10 (background location permission), 12 (foreground service
cannot start from background, approximate location choice), 13 (POST_NOTIFICATIONS), 14 (FOREGROUND_SERVICE_LOCATION + permission must be granted
before the start), 15 (foreground-service restrictions, no boot-time start for location).
