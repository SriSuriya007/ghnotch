import AppKit
import ServiceManagement
import SwiftUI

/// The app's Settings window (⌘,), tabbed:
/// General · AI · Media & HUD · Features
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            AISettingsView()
                .tabItem { Label("AI", systemImage: "sparkles") }
            MediaHUDSettingsView()
                .tabItem { Label("Media & HUD", systemImage: "slider.horizontal.3") }
            FeaturesSettingsView()
                .tabItem { Label("Features", systemImage: "switch.2") }
        }
        .frame(width: 520, height: 480)
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    @Bindable private var settings = AppSettingsStore.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchAtLoginError: String?
    @State private var widthOverrideEnabled = AppSettingsStore.shared.notchWidthOverride != nil

    var body: some View {
        Form {
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        applyLaunchAtLogin(enabled)
                    }
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section("Displays") {
                Picker("Show the notch on", selection: $settings.showOnDisplays) {
                    ForEach(ShowOnDisplays.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
            }

            Section("Behavior") {
                Toggle("Blend collapsed bar with the menu bar", isOn: $settings.blendCollapsed)
                Text("Off draws the island even when collapsed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                LabeledContent("Hover delay") {
                    Slider(value: $settings.hoverDwell, in: 0.0...0.5, step: 0.05) {
                        Text("Hover delay")
                    } minimumValueLabel: {
                        Text("0s")
                    } maximumValueLabel: {
                        Text("0.5s")
                    }
                    .frame(width: 200)
                }
                Text(String(format: "Expands after %.2fs of hovering the notch.", settings.hoverDwell))
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                LabeledContent("Max expanded height") {
                    Slider(value: $settings.expandedHeightFraction, in: 0.35...0.9, step: 0.05)
                        .frame(width: 200)
                }
                Text(String(format: "%.0f%% of screen height", settings.expandedHeightFraction * 100))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Transient timing") {
                LabeledContent("HUD duration") {
                    Slider(value: $settings.hudDuration, in: 0.5...5.0, step: 0.25)
                        .frame(width: 180)
                    Text(String(format: "%.2fs", settings.hudDuration))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                LabeledContent("Track peek duration") {
                    Slider(value: $settings.peekDuration, in: 0.5...6.0, step: 0.25)
                        .frame(width: 180)
                    Text(String(format: "%.2fs", settings.peekDuration))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                LabeledContent("Activity banner duration") {
                    Slider(value: $settings.activityDuration, in: 1.0...15.0, step: 0.5)
                        .frame(width: 180)
                    Text(String(format: "%.1fs", settings.activityDuration))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }

            Section("Performance & Gaming") {
                Toggle("Lightweight Game Mode", isOn: $settings.gameModeEnabled)
                Text("Suspends background polling, visualizer frames, and hover-expand for minimal CPU/GPU overhead.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Toggle("Auto-enable in fullscreen apps & games", isOn: $settings.autoGameModeInFullscreen)
                Toggle("Disable hover-expand in fullscreen", isOn: $settings.suppressHoverInFullscreen)
                Toggle("Hide notch completely in fullscreen", isOn: $settings.hideInFullscreen)
                Text("Orders the panel out for zero WindowServer compositing while gaming.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Notch width") {
                Toggle("Override automatic width", isOn: $widthOverrideEnabled)
                    .onChange(of: widthOverrideEnabled) { _, enabled in
                        settings.notchWidthOverride = enabled ? (settings.notchWidthOverride ?? 200) : nil
                    }
                if widthOverrideEnabled {
                    LabeledContent("Width") {
                        Slider(
                            value: Binding(
                                get: { settings.notchWidthOverride ?? 200 },
                                set: { settings.notchWidthOverride = $0 }
                            ),
                            in: 150...460,
                            step: 5
                        )
                        .frame(width: 200)
                    }
                    Text(String(format: "%.0f points", settings.notchWidthOverride ?? 200))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Could not update login item: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

// MARK: - AI

struct AISettingsView: View {
    @Bindable private var settings = SettingsStore.shared
    @Bindable private var appSettings = AppSettingsStore.shared
    @State private var didSave = false

    var body: some View {
        Form {
            Section("AI Endpoint") {
                TextField("Base URL", text: $settings.endpoint.baseURL)
                    .textContentType(.URL)
                TextField("Model", text: $settings.endpoint.model)
                SecureField("API Key (stored in Keychain)", text: $settings.apiKey)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        Button("OpenAI") { settings.endpoint = .openAI }
                        Button("Ollama (local)") { settings.endpoint = .ollama }
                        Button("LM Studio") { settings.endpoint = .lmStudio }
                        Button("Groq") { settings.endpoint = .groq }
                        Button("OpenRouter") { settings.endpoint = .openRouter }
                    }
                    .buttonStyle(.link)
                }
            }

            Section("Generation & Reliability") {
                Toggle("Stream responses (SSE)", isOn: $settings.endpoint.streamingEnabled)
                Toggle("Save command history", isOn: $appSettings.commandHistoryEnabled)
                TextField("System prompt (optional)", text: $settings.endpoint.systemPrompt)
                LabeledContent("Timeout") {
                    Slider(value: $settings.endpoint.timeoutSeconds, in: 5...300, step: 5)
                        .frame(width: 180)
                    Text("\(Int(settings.endpoint.clampedTimeout))s")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }

            Section {
                Text("Local commands always run on-device. Queries only reach the endpoint above when you submit.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Save") {
                        settings.save()
                        didSave = true
                    }
                    .keyboardShortcut(.defaultAction)

                    if didSave {
                        Label("Saved", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.footnote)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.endpoint) { didSave = false }
        .onChange(of: settings.apiKey) { didSave = false }
    }
}

// MARK: - Media & HUD

struct MediaHUDSettingsView: View {
    @Bindable private var settings = AppSettingsStore.shared
    @State private var axTrusted = MediaKeyInterceptor.isAccessibilityTrusted

    var body: some View {
        Form {
            Section("Now Playing") {
                Toggle("Show audio visualizer", isOn: $settings.visualizerEnabled)
                TextField("Optional mediaremote-adapter path", text: $settings.adapterPath)
                Text(
                    "Leave empty to auto-detect bundled/Homebrew adapter, "
                    + "MediaRemote (< macOS 15.4), or Music/Spotify."
                )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("System HUD & Privacy Dots") {
                Toggle(
                    "Replace volume & brightness keys (requires Accessibility)",
                    isOn: $settings.hudInterceptionEnabled
                )
                HStack {
                    Circle()
                        .fill(axTrusted ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(axTrusted ? "Accessibility permission granted" : "Accessibility permission needed")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !axTrusted {
                        Button("Grant…") {
                            MediaKeyInterceptor.promptAccessibilityIfNeeded()
                        }
                    }
                    Button("Refresh") {
                        axTrusted = MediaKeyInterceptor.isAccessibilityTrusted
                    }
                }
                Text("Two failed key writes automatically back off interception for that key class.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Toggle("Show camera & microphone privacy dots", isOn: $settings.privacyIndicatorsEnabled)
            }

            Section("Live Activities") {
                Toggle("Watch ~/Downloads for active downloads", isOn: $settings.downloadsWatcherEnabled)
                Toggle("Play sound when a timer finishes", isOn: $settings.soundOnTimerComplete)
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            axTrusted = MediaKeyInterceptor.isAccessibilityTrusted
        }
    }
}

// MARK: - Features

struct FeaturesSettingsView: View {
    @Bindable private var settings = AppSettingsStore.shared

    var body: some View {
        Form {
            Section("Expanded panel sections") {
                ForEach(ExpandedSection.allCases) { section in
                    Toggle(
                        section.displayName,
                        isOn: Binding(
                            get: { !settings.disabledSections.contains(section) },
                            set: { settings.setSection(section, enabled: $0) }
                        )
                    )
                    .disabled(section.isAlwaysOn)
                }
                Text("Clock & Battery stays on — it hosts the Settings gear.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("File Shelf") {
                Picker("Maximum held files", selection: $settings.shelfMaxItems) {
                    Text("Unlimited").tag(0)
                    Text("20 files").tag(20)
                    Text("50 files").tag(50)
                    Text("100 files").tag(100)
                    Text("250 files").tag(250)
                }
            }
        }
        .formStyle(.grouped)
    }
}
