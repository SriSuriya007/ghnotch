# gh-notch

**Your Mac's notch, reimagined. AI commands + media + calendar + file shelf — all in one place. Free. Open source. MIT.**

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange) ![License: MIT](https://img.shields.io/badge/license-MIT-green) ![Status: alpha](https://img.shields.io/badge/status-alpha-orange) ![CI](https://github.com/aymandakirgh/ghnotch/actions/workflows/ci.yml/badge.svg)

> **Status: alpha (v0.4 "The Morph").** The notch foundation, AI command bar, battery HUD, calendar, file shelf, swipe gestures, multi-display support, and a spring-driven state-machine core are built and tested in CI. Now Playing, custom HUDs, live activities, and notification mirroring are next — the full ladder to v1.0 lives in [docs/PARITY-ROADMAP.md](docs/PARITY-ROADMAP.md). Follow [Releases](https://github.com/aymandakirgh/ghnotch/releases) to track progress.

---

## Features

The table further down is the **v1.0 vision**. For what works *today*, see the [Roadmap](#roadmap) — shipped items are checked.

### AI Command Bar ✨ — the differentiator — *implemented (local + streaming remote)*
Type any command directly in the notch. gh-notch parses it **locally first** (math with `^`/`%`/`pi`/`e`, percentages, `timer 10m coffee`, unit conversions, word/character count, text transforms, `slug`, `urlencode`/`urldecode`, `json`, `uuid`, `hex`/`bin`/`dec`, `epoch`, media/audio controls, `settings`, `clear shelf` — all on-device), then streams anything else from any OpenAI-compatible endpoint (OpenAI, Ollama, LM Studio, Groq, OpenRouter — **your endpoint, your key, your data**) with multi-turn context, persisted history (Up/Down), timeouts, retries, and cancellation.

### Battery HUD — *implemented*
Clean battery indicator with charge level, charging state, time-remaining estimate, charging HUD flash, and low-battery live activity.

### Media Controls + Visualizer — *implemented (needs macOS Xcode verification)*
Album art with cached dominant-color accent, playback controls, interactive seek bar, track-change peek island, horizontal swipe track skip, and a playing-only audio visualizer. Fallback chain: optional `mediaremote-adapter` → nil-safe `MediaRemote` (< macOS 15.4) → AppleScript (Music/Spotify).

### Calendar — *implemented*
Your next event in the collapsed bar, a 15-minute live-activity countdown, and today's agenda when expanded. Privacy-first (EventKit access is requested lazily on expand) with cached date formatters.

### File Shelf with AirDrop — *implemented*
Drag files into the expanded panel to stage them across relaunch; drag out to Finder/apps, Reveal in Finder, Open, or AirDrop/Share. Defaults to **Unlimited** items (configurable in Settings → Features), with inline error surfacing.

### Custom HUD & Privacy Dots — *implemented (needs macOS Xcode verification)*
Public CoreAudio volume/mute monitoring, nil-safe DisplayServices brightness bridge, Caps Lock HUD, camera/microphone privacy dots (CoreMediaIO + CoreAudio), and optional `CGEvent` media-key interception with `InterceptSafety` automatic backoff (requires macOS Accessibility permission).

### Live Activities & Downloads Watcher — *implemented (needs macOS Xcode verification)*
Monotonic-clock live activity engine with timers (`timer 10m coffee` or `+5m`/`+10m`/`+25m` presets), event-driven `~/Downloads` watcher, calendar countdowns, low-battery alerts, and dismiss/restore controls.

---

## gh-notch vs alternatives

*Reflects the v1.0 vision. See the [Roadmap](#roadmap) for current status.*

| Feature | gh-notch | Boring Notch | NotchNook |
|---|---|---|---|
| Price | **Free** | Free | Paid |
| AI Command Bar | **Yes** | No | No |
| Open Source | **MIT** | GPL | Closed |
| Media Controls | **Yes** | Yes | Yes |
| Calendar | **Yes** | No | Yes |
| File Shelf | **Yes (Unlimited)** | No | Yes |
| Battery HUD | **Yes** | Yes | Yes |
| Custom HUD | **Yes** | No | No |
| Local AI (Ollama) | **Yes** | N/A | N/A |

---

## Requirements

- macOS 14 Sonoma or later
- Apple Silicon or Intel Mac (notch optional — degrades to a top-center bar without one)
- Xcode 16+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (to build from source)

---

## Installation

### Download the app

Grab the latest `.dmg` from the [**Releases**](https://github.com/aymandakirgh/ghnotch/releases) page. Each tagged version is built automatically by CI.

> **Early builds are unsigned.** Until the project is code-signed and notarized (tracked in [RELEASING.md](RELEASING.md)), macOS Gatekeeper will warn on first launch. To open an unsigned build: **right-click the app → Open → Open**. You only do this once.

### Homebrew

A Homebrew cask ships in [`Casks/gh-notch.rb`](Casks/gh-notch.rb). Once the first release is published it can be installed via a tap:

```bash
brew tap aymandakirgh/tap https://github.com/aymandakirgh/homebrewtap
brew install --cask gh-notch
```

(Until a signed build is available in the official homebrew-cask, the tap is the supported path.)

### Build from source

```bash
git clone https://github.com/aymandakirgh/ghnotch.git
cd ghnotch
brew install xcodegen      # the .xcodeproj is generated, not committed
xcodegen generate
open gh-notch.xcodeproj     # Xcode 16+
```

Set your signing team in **Signing & Capabilities**, then **⌘R**. See [DEVELOPMENT.md](DEVELOPMENT.md) for the full guide.

---

## Roadmap

Tracked release-by-release. ✅ = shipped, ⬜ = planned.

### v0.1 — Foundation & AI command bar *(current)*
- ✅ Notch panel foundation — `NSPanel` above the menu bar, runtime notch geometry, expand/collapse
- ✅ AI Command Bar — local commands (math, counts, transforms, date)
- ✅ AI Command Bar — remote dispatch (OpenAI / Ollama / any OpenAI-compatible endpoint)
- ✅ Settings window — endpoint config, API key stored in Keychain
- ✅ Battery HUD — level, charging state, time estimate
- ✅ CI (build + test + lint) and a signed-release pipeline

### v0.2 — Media & time
- ✅ Calendar — next event in the collapsed bar + today's agenda when expanded
- ⬜ Media controls + now-playing
- ⬜ Album-art audio visualizer
- ⬜ Reminders + mini-calendar

### v0.3 — Files & system
- ✅ File Shelf — drag-in, drag-out, AirDrop, persistence across relaunch

### v0.4 — The Morph *(current)*
- ✅ State-machine core (collapsed / peek / activity / HUD / expanded) with priority + auto-dismiss rules
- ✅ Spring-driven island morph in a fixed panel (no window resizing), Reduce Motion respected
- ✅ Swipe gestures — two-finger swipe down opens, up closes (trackpad + Magic Mouse)
- ✅ Multi-display: built-in-only or all displays, pill on notchless screens, clamshell fallback
- ✅ Settings tabs: launch at login, hover delay, notch-width override, per-feature toggles
- ✅ Content-driven expanded height (scrolls past the cap), event-driven battery/calendar monitors

### The road to v1.0 — free Alcove-parity ([full plan](docs/PARITY-ROADMAP.md))
- ⬜ v0.5 Now Playing + audio visualizer
- ⬜ v0.6 Customizable HUDs (volume / brightness / backlight / caps lock) + camera-mic privacy dots
- ⬜ v0.7 Live activity engine (timers, downloads, device connect, calendar countdown)
- ⬜ v0.8 Notification mirroring in the notch
- ⬜ v0.9 Lock-screen widgets (experimental) + delight pass
- ⬜ v1.0 Performance gate, streaming AI + history, launch

---

## Free & open — forever

gh-notch is and will remain **free and open source under the [MIT license](LICENSE)**. No paid tiers, no ads, **no telemetry**. Your AI queries go only to the endpoint *you* configure; everything the local handlers resolve never leaves your Mac. Contributions welcome.

---

## Contributing

Pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first. For architecture context, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md); to cut a release, see [RELEASING.md](RELEASING.md).

---

## License

[MIT](LICENSE) — free to use, modify, and distribute.

---

*Questions or want to collaborate? → [growthackers.io](https://growthackers.io)*
