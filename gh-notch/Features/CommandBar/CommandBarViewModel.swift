import Foundation
import Observation

/// State for the command-bar input, live streaming output, command history,
/// multi-turn conversation context, and local action execution.
///
/// Flow: parse locally first (privacy-first). Local commands execute offline
/// (including `timer`, media controls, conversions, JSON, etc.). Unrecognized
/// queries stream from the user's configured OpenAI-compatible endpoint.
@Observable
@MainActor
final class CommandBarViewModel {

    static let maxHistoryItems = 50
    private static let historyDefaultsKey = "ai.commandHistory"

    var input: String = ""
    private(set) var result: CommandResult?
    private(set) var isLoading = false
    private(set) var history: [String] = []
    private(set) var conversation: [ChatMessage] = []

    /// Hook wired by `NotchView` / `PanelManager` to run local actions
    /// (timers, media controls, Settings, Shelf clear).
    @ObservationIgnored var onAction: ((CommandAction) -> Void)?

    @ObservationIgnored private let parser: CommandParser
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let appSettings: AppSettingsStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Test seam: when set, used instead of building a dispatcher from settings.
    @ObservationIgnored private let dispatcherOverride: AIDispatching?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inFlightTask: Task<Void, Never>?
    @ObservationIgnored private var historyCursor: Int?
    @ObservationIgnored private var draftBeforeHistory = ""

    init(
        parser: CommandParser = CommandParser(),
        settings: SettingsStore = .shared,
        appSettings: AppSettingsStore = .shared,
        defaults: UserDefaults = .standard,
        dispatcher: AIDispatching? = nil
    ) {
        self.parser = parser
        self.settings = settings
        self.appSettings = appSettings
        self.defaults = defaults
        self.dispatcherOverride = dispatcher
        self.history = defaults.stringArray(forKey: Self.historyDefaultsKey) ?? []
    }

    /// Parse and resolve the current input. Local commands resolve synchronously
    /// and execute their action; unrecognized ones stream from the configured AI
    /// endpoint when available.
    func submit() async {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, let local = parser.parse(prompt) else { return }

        recordHistory(prompt)
        historyCursor = nil

        if local.handledLocally {
            cancelInFlight()
            result = local
            if local.action != .none {
                onAction?(local.action)
            }
            return
        }
        guard settings.canDispatchRemotely else {
            result = local
            return
        }
        await dispatchRemote(prompt: prompt)
    }

    /// Live, on-device preview while the user types (never touches the network
    /// and never executes side-effect actions until explicit submit).
    func previewLocal() {
        guard !isLoading else { return }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            result = nil
            return
        }
        if let local = parser.parse(input), local.handledLocally {
            result = local
        } else {
            result = nil
        }
    }

    /// Recall the previous command in history (Up arrow).
    func recallPreviousHistory() {
        guard appSettings.commandHistoryEnabled, !history.isEmpty else { return }
        if let cursor = historyCursor {
            let next = min(cursor + 1, history.count - 1)
            historyCursor = next
            input = history[next]
        } else {
            draftBeforeHistory = input
            historyCursor = 0
            input = history[0]
        }
    }

    /// Step forward in command history toward the unsent draft (Down arrow).
    func recallNextHistory() {
        guard let cursor = historyCursor else { return }
        if cursor == 0 {
            historyCursor = nil
            input = draftBeforeHistory
        } else {
            let next = cursor - 1
            historyCursor = next
            input = history[next]
        }
    }

    /// Cancel an active remote request without wiping input.
    func cancelInFlight() {
        generation &+= 1
        inFlightTask?.cancel()
        inFlightTask = nil
        isLoading = false
    }

    /// Clear input, active request, and result (e.g. on collapse or Esc).
    func reset() {
        cancelInFlight()
        input = ""
        result = nil
        historyCursor = nil
        draftBeforeHistory = ""
    }

    /// Clear saved command history and multi-turn conversation memory.
    func clearHistory() {
        history = []
        conversation = []
        historyCursor = nil
        defaults.removeObject(forKey: Self.historyDefaultsKey)
    }

    /// Whether the panel should stay open rather than collapse when pointer leaves.
    var shouldStayOpen: Bool {
        isLoading || !input.isEmpty || result != nil
    }

    // MARK: - Remote streaming dispatch

    private func dispatchRemote(prompt: String) async {
        cancelInFlight()
        let dispatch = generation
        isLoading = true
        result = nil

        let dispatcher = dispatcherOverride
            ?? OpenAICompatibleDispatcher(endpoint: settings.endpoint, apiKey: settings.apiKey)
        let priorMessages = conversation
        let task = Task { [weak self] in
            var accumulated = ""
            do {
                let stream = dispatcher.stream(prompt: prompt, history: priorMessages)
                for try await chunk in stream {
                    guard let self, self.generation == dispatch, !Task.isCancelled else { return }
                    accumulated += chunk
                    self.result = CommandResult(output: accumulated, handledLocally: false)
                }
                guard let self, self.generation == dispatch else { return }
                let trimmed = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    self.result = CommandResult(output: trimmed, handledLocally: false)
                    self.conversation.append(ChatMessage(role: "user", content: prompt))
                    self.conversation.append(ChatMessage(role: "assistant", content: trimmed))
                    // Keep last 10 turns (20 messages) to bound context growth.
                    if self.conversation.count > 20 {
                        self.conversation = Array(self.conversation.suffix(20))
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.generation == dispatch else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.result = CommandResult(output: message, handledLocally: false)
            }
            if let self, self.generation == dispatch {
                self.isLoading = false
                self.inFlightTask = nil
            }
        }
        inFlightTask = task
        await task.value
    }

    private func recordHistory(_ prompt: String) {
        guard appSettings.commandHistoryEnabled else { return }
        history.removeAll { $0 == prompt }
        history.insert(prompt, at: 0)
        if history.count > Self.maxHistoryItems {
            history = Array(history.prefix(Self.maxHistoryItems))
        }
        defaults.set(history, forKey: Self.historyDefaultsKey)
    }
}
