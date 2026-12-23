# Changelog

All notable changes to gh-notch. Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are git tags (`vX.Y.Z`) and each tagged release ships a DMG built by CI. This file is permanent — the changelog never goes dark.

## [Unreleased] — Full Feature Unlock & Performance Pass

### Added
- **Now Playing (end-to-end):** `AdapterNowPlayingSource` (`mediaremote-adapter` subprocess), `DirectMediaRemoteSource` (nil-safe `dlopen`/`dlsym` on macOS < 15.4), `AppleScriptNowPlayingSource` (Music/Spotify fallback without launching them), `NowPlayingModel` (artwork + dominant-color accent cached per track identity, playing-only visualizer loop), `NowPlayingPeekView`, and `NowPlayingExpandedView` with interactive seek bar and controls. Horizontal swipes skip tracks (or cycle live activities).
- **Custom HUD & Privacy Dots:** `SystemAudioController` (public CoreAudio volume/mute + listener), `BrightnessController` (nil-safe `dlopen`/`dlsym` DisplayServices), optional `MediaKeyInterceptor` (`CGEvent` tap with `InterceptSafety` fail-safe backoff and `Option+Shift` fine steps), `PrivacyIndicatorMonitor` (public CoreMediaIO + CoreAudio camera/mic dots), `HUDController`, and `HUDTransientView` (16-segment bar + hot-zone glow).
- **Live Activities & Downloads Watcher:** `DownloadsWatcher` (event-driven `DispatchSource` on `~/Downloads`), `ActivityCenter` (monotonic clock, idle-zero-CPU ticker, timer engine, calendar countdowns, low-battery alerts, dismiss/restore), `ActivityTransientView`, and `ActivitiesExpandedView` with quick timer presets (`+5m`, `+10m`, `+25m`).
- **Lightweight Game & Fullscreen Mode:** `FullscreenMonitor` + pure `FullscreenLogic` (event-driven on Space/app switches, zero polling loop, zero Accessibility permission). Automatically suspends `AppleScript` polling, fully invalidates `PrivacyIndicatorMonitor`'s timer (0 wakeups), stops visualizer frames, suppresses non-critical track peeks, and blocks accidental top-edge hover-expand in fullscreen apps/games. Optional `Hide notch completely in fullscreen` orders the panel out for zero WindowServer compositing overhead, plus manual `game mode` / `quiet` command-bar toggle and Settings controls.
- **AI Command Bar v2:** SSE streaming, multi-turn conversation memory (last 10 turns), persisted command history (Up/Down arrow recall), cancel in-flight requests, request timeout (5–300s), exponential backoff retry on 429/502/503/504, server error extraction, 16 MB response cap, `systemPrompt`/`temperature`/`maxTokens`, presets for OpenAI/Ollama/LM Studio/Groq/OpenRouter, and unrestricted scrollable output.
- **Offline Command Parser expansion:** `timer <duration> [label]`, `cancel timers`, `play`/`pause`/`next`/`prev`/`mute`, `uuid`, `hex`/`bin`/`dec`, `convert <n> <from> to <to>`, `urlencode`/`urldecode`, `slug`, `json`, `epoch`, `settings`, `clear shelf`. Arithmetic now supports `^`, `%`, unary `+`, `pi`, `e`, and nesting-depth protection.
- **Settings expansion:** `Media & HUD` tab, expanded height cap slider (35%–90%), transient duration controls, configurable File Shelf limit (defaults to Unlimited), and optional `mediaremote-adapter` path override.
- `NSAppleEventsUsageDescription` in `Info.plist` and `project.yml` for the AppleScript playback fallback.
- New unit tests (`ActivityCenterTests` plus expanded `NotchLayoutTests`, `ArithmeticEvaluatorTests`, `CommandParserTests`, `AIDispatcherTests`, `ShelfStoreTests`, `SectionsLogicTests`, `AdversarialReviewTests`).

### Changed
- **Performance:** `ClockModel` ticks aligned to the minute boundary (~60× fewer wakeups, instant wake resync); `NowPlayingModel` gates its 12 fps visualizer strictly to visible `.peek`/`.expanded` states (0 fps when collapsed); `AppleScriptNowPlayingSource` sleeps when neither Music nor Spotify is running and adapts intervals (2s playing, 5s paused, suspended in Game Mode); `PrivacyIndicatorMonitor` invalidates its timer during Game Mode; `NotchViewModel` caches `NotchLayout` and skips redundant geometry updates; `NotchPanel.applyPanelEnvelope()` skips no-op `setFrame` calls; `NotchHostingView.hitTest(_:)` exits early outside panel bounds; `PanelManager` updates width/height/durations/feature flags live without tearing down windows; `CalendarFormatting` caches `DateFormatter`s under a lock; `CommandParser.format` avoids `NumberFormatter` allocation/mutation.
- **Restrictions lifted:** File Shelf defaults to unlimited items (`maxItems = 0`, configurable in Settings); AI response display scrolls instead of clamping to 2 lines; `ExpandedSection` enables Now Playing and Live Activities by default; expanded height cap is user-configurable up to 90%.
- **Security & reliability:** Keychain items now use atomic `SecItemUpdate` and `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`; `AIEndpoint` restricts URL schemes to `http`/`https`; `CommandParser` fixes Unicode-safe anchored prefix slicing; `ShelfStore` surfaces staging errors instead of swallowing them and uses a cancellable drag-out task.

### Fixed
- Retain cycle in `CalendarModel`'s `EKEventStoreChanged` observer (missing outer `[weak self]`).
- Wide-notch invariant in `NotchLayout.islandSize` (`collapsed <= transient <= expanded` for `notchWidth > 204`).
- Potential `UInt64` trap in `NotchViewModel.scheduleAutoDismiss` on non-positive/non-finite delays.
- File-descriptor leak risk in `DownloadsWatcher` cancellation handler during `deinit`.
- Dead `NotchPanel.repositionToActiveScreen()` method removed.
- Pre-existing SwiftLint warnings (`BatteryTests.swift` import order, `NowPlayingLogicTests.swift` line length).

## [0.4.0] — 2026-07-13 — "The Morph"

The foundation rework everything after rides on (see `docs/PARITY-ROADMAP.md`).

### Added
- State-machine core: collapsed / peek / activity / HUD / expanded with priority rules (HUD > activity > peek, expanded outranks all), kind-tagged auto-dismiss timers, pin-aware collapse.
- Swipe gestures: two-finger swipe down opens, swipe up closes/dismisses; Magic Mouse supported (8× amplification); haptic tick on commit; momentum tails can never re-trigger.
- Multi-display: one panel per selected screen (built-in only, or all displays), drawn pill on notchless screens (185pt default), clamshell fallback, debounced rebuild on display changes.
- Settings tabs: General (launch at login, show-on displays, collapsed blend, hover delay, notch-width override), AI (unchanged), Features (per-section toggles; the status row stays on — it hosts the gear).
- Content-driven expanded height with a 60%-of-screen cap and internal scrolling; the fixed 410pt panel is gone.
- CHANGELOG.md (this file) and `docs/PARITY-ROADMAP.md` (the v0.4→v1.0 ladder).

### Changed
- The panel window is pre-sized to its maximum envelope and never resizes; expand/collapse is a pure SwiftUI spring morph (Reduce Motion falls back to a short fade). Hit-testing constrains events to the visible island so the envelope can't swallow clicks.
- BatteryMonitor is event-driven (IOKit power-source notifications + 5-minute safety poll; was a 30s poll). Calendar refreshes on `EKEventStoreChanged`. All models are `@MainActor`.
- Clicking a system permission dialog no longer collapses the panel from under it (click-away is pin-aware — a v0.2 bug).

### Fixed
- The stale in-repo Homebrew cask now points at the stable `releases/latest/download/gh-notch.dmg` asset instead of a 404ing v0.1.0 URL.

## [0.3.0] — 2026-07 — File Shelf

Drag files in to stage them (survives relaunch), drag out to Finder/apps, share/AirDrop per chip; 43 shelf tests; adversarial-review pass (21 findings fixed).

## [0.2.0] — 2026-07 — Calendar

Next event in the collapsed bar, today's agenda expanded; lazy EventKit permission (prompt only on expand); timezone-safe day windowing.

## [0.1.5] — 2026-06 — Polish

Real app icon, click-through collapsed placement, premium dropdown animation, command-bar live preview + new local commands (reverse, base64, percent-of).

## [0.1.0] — 2026-06 — Foundation

Notch panel above the menu bar (runtime-sampled geometry, no hardcoded models), AI command bar (local-first parse → optional OpenAI/Ollama-compatible endpoint, 🔒/☁️ provenance badges, Keychain-only key), battery HUD, clock, Settings; CI build+test+lint and tag→DMG release pipeline.
