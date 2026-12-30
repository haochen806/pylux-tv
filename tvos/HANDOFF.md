# Pylux tvOS port — handoff

For whoever (person or coding agent) compiles, fixes and runs this on a Mac.
Read this whole file before running anything.

## 1. Status

| Item | State |
|---|---|
| Base | `forward-technologies-llc/pylux` @ `ca87a49a12bab071948f565ca53ffdad790775d3` (2026-08-13) |
| What exists | A tvOS app target (`tvos/`), written to compile against the iOS app's bridge and services |
| Compiled? | **No. Never.** It was written on Linux with no Xcode. Only a syntax-level parse (tree-sitter) and manual API review were done. Expect compile errors. |
| Run on a device? | No |
| Your job | Get it building (simulator first, then Apple TV), fix what breaks, run the checks in §8, report back |

Scope of this version (MVP):

- **In:** local-network Remote Play on Apple TV 4K — find/add console, register with link code, wake, stream 1080p60, DualSense input + rumble + adaptive triggers, in-stream menu.
- **Out (do not build now):** internet Remote Play (PSN holepunch), cloud play, PSN sign-in, upscaling / frame interpolation, App Store packaging, app icon / top shelf art.

## 2. Assumed environment

| Fact | Value |
|---|---|
| Mac | Apple silicon, Xcode installed (version not checked — run `./tvos/build.sh doctor`) |
| Apple TV | Apple TV 4K. **Not yet paired with Xcode.** |
| Developer account | **No paid account.** Use a free Personal Team: apps expire after 7 days, re-run `./build.sh device` to renew |
| Console | PS5 on the same LAN |

## 3. Layout

| Path | What |
|---|---|
| `tvos/project.yml` | XcodeGen spec. The `.xcodeproj` is generated and git-ignored — edit the spec |
| `tvos/build.sh` | All build / install / log commands. Header documents every mode and env knob |
| `tvos/PyluxTV/App/PyluxTVApp.swift` | Entry point; TV defaults (1080p, 30 Mbps, HEVC) on first launch |
| `tvos/PyluxTV/Views/TVHomeView.swift` | Console grid, add-by-IP, wake, connect |
| `tvos/PyluxTV/Views/TVRegistrationView.swift` | Link-code registration, typed PSN account ID |
| `tvos/PyluxTV/Views/TVManualHostView.swift` | Add console by IP |
| `tvos/PyluxTV/Views/TVSettingsView.swift` | Resolution / fps / codec / bitrate / controller toggles |
| `tvos/PyluxTV/Stream/TVStreamViewController.swift` | Stream screen (`GCEventViewController`), menu logic, PS-button tap |
| `tvos/PyluxTV/Stream/TVStreamOverlay.swift` | SwiftUI overlay: connecting, stats, menu, login PIN, errors |
| `tvos/PyluxTV/Support/TVShims.swift` | `DisplayMode` + no-op `PictureInPictureManager` (iOS-only types shared code names) |
| `tvos/PyluxTV/Support/PsnAccountID.swift` | Numeric / base64 account-ID parsing |

Shared from `ios/Pylux` by path (see `project.yml`): all of `Bridge/`, `Models/{HostModels,StreamState,CloudModels}`, `Services/{SecureStore,StreamSession,StreamInput,StreamRumbleFeedback,StreamTriggerFeedback,PsnTokenManager}`, `Views/{StreamVideoView,SettingsView}`.

The C library needs **no source changes**: `tvos/build.sh lib` configures the existing `ios/CMakeLists.txt` with the ios-cmake toolchain's `TVOS` / `SIMULATORARM64_TVOS` platforms.

## 4. Changes made to shared iOS files

Keep iOS behaviour identical. If you must touch more shared files, use `#if os(tvOS)` and list them in your report.

| File | Change | iOS effect |
|---|---|---|
| `ios/Pylux/Views/SettingsView.swift` | `SwiftUI`/`UniformTypeIdentifiers`/`WebKit` imports and everything from `struct SettingsView` to end of file wrapped in `#if !os(tvOS)`. The preference types above it stay shared | None |
| `ios/Pylux/Services/StreamInput.swift` | CoreMotion use fenced with `#if !os(tvOS)`; on tvOS prefer a controller with an extended gamepad over the Siri Remote; new `physicalInputSuspended` property (default `false`) | None intended. `physicalInputSuspended` is never set on iOS |
| `CLAUDE.md` | tvOS build line and notes | Docs only |

## 5. Human-only steps — ask the owner, do not attempt yourself

| # | Step | Needed before |
|---|---|---|
| H1 | Xcode › Settings › Accounts: sign in with his Apple ID (creates the Personal Team) | Device build |
| H2 | Pair the Apple TV: Apple TV Settings › Remotes and Devices › Remote App and Devices (leave open); Mac: Xcode › Window › Devices and Simulators › select the Apple TV › enter the code | Device build |
| H3 | Apple TV Settings › Privacy & Security › Developer Mode › On, restart (the option appears after pairing) | Device install |
| H4 | First launch of a free-signed app may need the developer profile trusted on the Apple TV (Settings › General › Device Management) | First run |
| H5 | PS5: Settings › System › Remote Play › Enable Remote Play; Power Saving › Features Available in Rest Mode › Stay Connected to the Internet + Enable Turning On PS5 from Network | Streaming / wake |
| H6 | PSN account ID: run `python3 scripts/psn-account-id.py` on the Mac (needs `pip3 install requests`; he signs in to PSN in his own browser and pastes the redirect URL back). Output is the base64 ID to type into the app. He enters his own credentials; you do not. If that script's login flow no longer works (not tested), the account ID is also shown by a desktop chiaki-ng / Pylux install after its PSN login | Registration |
| H7 | PS5: Settings › System › Remote Play › Link Device → 8-digit code typed into the app | Registration |
| H8 | Pair the DualSense with the Apple TV: hold PS + Create until the light bar flashes; Apple TV Settings › Remotes and Devices › Bluetooth | Playing |

The Team ID for `PYLUX_TV_TEAM_ID` is visible after H1 (Xcode › Settings › Accounts › team › or the `DEVELOPMENT_TEAM` Xcode writes when he picks the team once in the generated project). If automatic signing cannot be driven from the command line with a free account, have the owner open `tvos/PyluxTV.xcodeproj`, pick the team under Signing & Capabilities and press Run once; afterwards `./build.sh device` should work.

## 6. Build order

Work in this order; do not skip to the device.

```bash
git submodule update --init third-party/nanopb third-party/jerasure third-party/gf-complete third-party/curl
cd tvos
./build.sh doctor          # prerequisites; installs nothing
./build.sh lib sim         # C library for the simulator only (first run downloads mbedTLS, opus, json-c, miniupnpc)
./build.sh sim             # generate project, build app, install + launch in the tvOS simulator, start logs
./build.sh logs
# ... fix compile errors until the simulator runs the app (§7) ...
./build.sh lib device
PYLUX_TV_TEAM_ID=XXXXXXXXXX ./build.sh device    # after H1–H3
```

`jerasure` and `gf-complete` are hosted on `git.sr.ht`; if that host is unreachable, tell the owner rather than substituting another source.

## 7. Where it is most likely to break

Ranked by likelihood. "Unverified" means I could not check it without Xcode.

| # | Risk | Symptom | What to do |
|---|---|---|---|
| 1 | Swift type errors in `tvos/PyluxTV/**` | Compiler errors | Fix in place. Likely spots: actor-isolation on closures (`Task { @MainActor … }`, Combine sinks), `session.$state` access (the property is `private(set)`), tvOS-unavailable SwiftUI modifiers |
| 2 | A shared iOS file uses an API tvOS lacks | "unavailable in tvOS" in an `ios/Pylux` file | Fence with `#if os(tvOS)`; do not fork the file. `ChiakiAudioOutputIOS.m` (`AVAudioSession` setters) and `StreamRumbleFeedback.swift` (`kSystemSoundID_Vibrate`) are the ones I was least sure of |
| 3 | A dependency fails to compile for tvOS | CMake/ninja error in curl (Secure Transport), mbedTLS, miniupnpc, json-c or opus; typically a `__TVOS_PROHIBITED` call (`fork`, `system`) or a failed feature probe | Prefer a CMake option that disables the offending feature over patching sources. `lib/` itself has no such calls (checked). Report what you changed |
| 4 | Toolchain platform names / deployment flags | CMake configure error, or `-Werror` on an "overriding … version-min" warning | The script passes `-DDEPLOYMENT_TARGET=13.0` to match the 13.0 the root `CMakeLists.txt` forces. Adjust in `build_lib_one` only |
| 5 | Link errors | Undefined symbols / framework not found | Edit `OTHER_LDFLAGS` in `project.yml`. I left out `CoreServices` and `AVKit` (present in the iOS project) on purpose; add back only if the linker asks |
| 6 | XcodeGen spec details | `xcodegen` error, or headers/sources missing from the target | Fix `project.yml`. Per-SDK keys like `"HEADER_SEARCH_PATHS[sdk=appletvos*]"` are the part to check |
| 7 | Free-account signing from the CLI | `xcodebuild` provisioning errors | See end of §5. Bundle ID must be unclaimed: set `PYLUX_TV_BUNDLE_ID` to something unique to the owner |
| 8 | No app icon | Possible asset/validation complaint | None is defined (not required for a development install as far as I know). If the build insists, add a minimal tvOS "App Icon & Top Shelf Image" brand asset and tell the owner it is a placeholder |
| 9 | Console discovery finds nothing on the Apple TV | Empty console list on device (simulator may differ) | Discovery sends UDP broadcast; Apple platforms can require the multicast entitlement, which a free account cannot get. **Unverified for tvOS.** Not a blocker: "Add Console by IP" uses unicast for registration, wake and streaming. Record which it is |
| 10 | Circle / Options leave the stream | Pressing ○ during play pops the stream or exits to Home | This is what `GCEventViewController` + `controllerUserInteractionEnabled = false` is for (`TVStreamViewController.updateInteraction`). If it still happens, check the controller is in the responder chain (it calls `becomeFirstResponder()` when play starts) before trying anything else |
| 11 | PS button on the pad | Pressing PS drops to the tvOS Home screen and the stream ends | Expected unless `preferredSystemGestureState = .disabled` is honoured on tvOS (**unverified**). The in-stream menu has a "PS Button" item for this. Just record the behaviour |

## 8. Checks to run and report

Compiling is not verification. For each row report pass / fail / not run, with the log lines that show it.

**Simulator (no console needed)**

| # | Check |
|---|---|
| S1 | `./build.sh sim` builds with zero errors; note warnings in `tvos/PyluxTV/**` |
| S2 | App launches to the home screen; no crash in `logs` |
| S3 | Focus moves between the three action buttons; Settings opens; each picker and toggle changes and survives relaunch |
| S4 | Add Console by IP adds a card; selecting it opens Register with the IP prefilled; context menu (long-press select) offers Register / Remove |
| S5 | iOS still builds: `cd ios && ./build.sh dev` (simulator) compiles — the two shared files changed |

**Apple TV + PS5 (needs the owner for H1–H8)**

| # | Check |
|---|---|
| D1 | PS5 appears by discovery, or record that only add-by-IP works (risk 9) |
| D2 | Registration succeeds; card shows "Registered" |
| D3 | Wake from rest mode works |
| D4 | Stream connects; video and audio play; stats row shows resolution / fps / bitrate |
| D5 | DualSense: sticks, d-pad, face buttons, triggers, touchpad click reach the game; ○ and OPTIONS do **not** leave the stream (risk 10) |
| D6 | Menu opens with Siri Remote Back and with OPTIONS+SHARE held 2 s; while it is open the pad does not move anything in the game; Resume returns without a stray button press in-game |
| D7 | "PS Button" opens the PS5 control centre; Disconnect returns to the home screen and the PS5 stops streaming |
| D8 | Rumble and adaptive triggers in a game that uses them |
| D9 | Press Home on the Siri Remote mid-stream: session ends cleanly, relaunch works |
| D10 | 20 minutes of play: no screensaver, no audio drift, note dropped frames and bitrate from the stats row |

## 9. Rules for this work

- Private use on the owner's own devices. **Do not push, open pull requests, or publish anything** unless he asks.
- Commit locally in small steps with messages that say what was broken and how you know it is fixed.
- Do not change protocol or streaming behaviour in `lib/` to get the build green. If the lib must change for tvOS, stop and describe the change first.
- Follow the repo's `CLAUDE.md` (build scripts, the `_ex` setter rule, logs).
- Never ask the owner for his PSN password, and do not type credentials for him; H6 is his to do.
- If a device-side check needs the owner (pairing, codes, pressing buttons), ask once with the exact steps and wait.

## 10. Upstream notes (not fixed here, for the owner to decide)

- `StreamPreferences.streamStatsOverlayEnabled` is missing from that struct's `CodingKeys`/`encode`/`init(from:)` in `ios/Pylux/Views/SettingsView.swift`, so the iOS stats toggle is not persisted. The tvOS app keeps its own flag in `UserDefaults` (`TVDefaults.statsOverlayEnabled`) instead of changing iOS behaviour.
- The project is AGPL-3.0. Private use carries no obligation; distributing a build does.

## 11. After the MVP runs (context only)

| Next | Where it hooks in |
|---|---|
| Metal renderer + spatial upscaling (MetalFX / FSR1 / small CNN) | `PyluxVideoDecoder.frameCallback` already hands out each decoded `CVPixelBuffer`. Today frames go to `AVSampleBufferDisplayLayer`; a Metal view would replace `StreamVideoUIView`'s layer. The decoder requests 8-bit `420v` output — HDR would need a 10-bit format there first |
| PSN sign-in on TV (QR / device flow) | `PsnTokenManager` is already in the target and is plain `URLSession`; only the UI is missing |
| Internet Remote Play | `HolepunchBridge` and the PSN path in `StreamSession` already compile into the target; needs sign-in first |
| App icon, top shelf | Asset catalog + `ASSETCATALOG_COMPILER_APPICON_NAME` in `project.yml` |
