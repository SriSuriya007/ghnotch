import Foundation

/// Action emitted by a local command for the view model / panel to execute.
/// Pure value type so `CommandParser` stays free of UI and system dependencies.
enum CommandAction: Equatable {
    case none
    case startTimer(duration: TimeInterval, label: String?)
    case clearTimers
    case playPause
    case nextTrack
    case previousTrack
    case toggleMute
    case toggleGameMode
    case openSettings
    case clearShelf
}

/// Outcome of parsing a command-bar entry.
struct CommandResult: Equatable {
    /// Text to show the user.
    let output: String
    /// `true` when a local handler resolved the command without leaving the
    /// device. `false` means the input can be dispatched to the user's
    /// configured AI endpoint.
    let handledLocally: Bool
    /// Optional side-effect triggered when the user explicitly submits the command.
    let action: CommandAction

    init(output: String, handledLocally: Bool, action: CommandAction = .none) {
        self.output = output
        self.handledLocally = handledLocally
        self.action = action
    }
}

/// Privacy-first, offline-first command parser.
///
/// Every entry is parsed locally first — nothing leaves the Mac unless the user
/// submits an unrecognized query to a configured AI endpoint.
///
/// Supported local commands:
/// - Arithmetic: `2 + 2 * (3 - 1)`, `2^10`, `17 % 5`, `pi * 2`, `20% of 80`
/// - Timers: `timer 10m coffee`, `timer 1h30m focus`, `cancel timers`
/// - Media / audio: `play`, `pause`, `next`, `prev`, `mute`
/// - Text: `count`/`wc`, `upper`/`lower`, `reverse`, `slug`, `base64`/`unbase64`,
///   `urlencode`/`urldecode`, `json <text>`
/// - Developer & units: `uuid`, `hex`/`bin`/`dec <n>`, `epoch [unix]`,
///   `convert <n> <from> to <to>`
/// - Utilities: `date`, `time`, `now`, `settings`, `clear shelf`, `help`
struct CommandParser {

    /// Injectable clock so `date`/`time`/`epoch` are deterministic in tests.
    var now: () -> Date = Date.init

    /// Parse `raw`. Returns `nil` for empty input (nothing to show).
    func parse(_ raw: String) -> CommandResult? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        let lowered = input.lowercased()

        if let simple = parseExactCommand(lowered) {
            return simple
        }
        if let timer = TimerParsing.parseTimerCommand(input) {
            let labelPart = timer.label.map { " (\($0))" } ?? ""
            let formatted = NowPlayingLogic.timeLabel(timer.duration)
            return local(
                "Start timer: \(formatted)\(labelPart)",
                action: .startTimer(duration: timer.duration, label: timer.label)
            )
        }
        if let prefixed = parsePrefixedCommand(input) {
            return prefixed
        }
        if let converted = Self.parseConversion(input) {
            return local(converted)
        }
        if let value = Self.percentage(of: input) {
            return local(Self.format(value))
        }
        if let value = ArithmeticEvaluator.evaluate(input) {
            return local(Self.format(value))
        }

        return CommandResult(
            output: "No local handler. Add an AI endpoint in Settings to send this to your model.",
            handledLocally: false
        )
    }

    // MARK: - Exact & prefixed command dispatch

    private func parseExactCommand(_ lowered: String) -> CommandResult? {
        switch lowered {
        case "help":
            return local(Self.helpText)
        case "date", "time", "now":
            return local(Self.formatDate(now()))
        case "epoch", "unix":
            return local(String(Int(now().timeIntervalSince1970)))
        case "uuid":
            return local(UUID().uuidString.lowercased())
        case "play", "pause", "playpause":
            return local("Toggled playback", action: .playPause)
        case "next", "skip":
            return local("Skipped to next track", action: .nextTrack)
        case "prev", "previous":
            return local("Returned to previous track", action: .previousTrack)
        case "mute", "unmute":
            return local("Toggled audio mute", action: .toggleMute)
        case "gamemode", "game mode", "lowpower", "low power", "quiet":
            return local("Toggled Lightweight Game Mode", action: .toggleGameMode)
        case "cancel timer", "cancel timers", "clear timers", "stop timers":
            return local("Cleared active timers", action: .clearTimers)
        case "settings", "prefs", "preferences":
            return local("Opened Settings", action: .openSettings)
        case "clear shelf":
            return local("Cleared File Shelf", action: .clearShelf)
        default:
            return nil
        }
    }

    private func parsePrefixedCommand(_ input: String) -> CommandResult? {
        if let rest = remainder(after: "count ", in: input) ?? remainder(after: "wc ", in: input) {
            let words = rest.split { $0.isWhitespace }.count
            return local("\(words) words · \(rest.count) characters")
        }
        if let rest = remainder(after: "upper ", in: input) {
            return local(rest.uppercased())
        }
        if let rest = remainder(after: "lower ", in: input) {
            return local(rest.lowercased())
        }
        if let rest = remainder(after: "reverse ", in: input) {
            return local(String(rest.reversed()))
        }
        if let rest = remainder(after: "slug ", in: input) {
            return local(Self.slugify(rest))
        }
        if let rest = remainder(after: "base64 ", in: input) {
            return local(Data(rest.utf8).base64EncodedString())
        }
        if let rest = remainder(after: "unbase64 ", in: input) {
            guard let data = Data(base64Encoded: rest) else {
                return local("Invalid base64")
            }
            guard let decoded = String(data: data, encoding: .utf8) else {
                return local("Decoded bytes are not valid UTF-8")
            }
            return local(decoded)
        }
        if let rest = remainder(after: "urlencode ", in: input) {
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            return local(rest.addingPercentEncoding(withAllowedCharacters: allowed) ?? rest)
        }
        if let rest = remainder(after: "urldecode ", in: input) {
            guard let decoded = rest.removingPercentEncoding else {
                return local("Invalid percent-encoding")
            }
            return local(decoded)
        }
        if let rest = remainder(after: "json ", in: input) {
            return local(Self.prettyJSON(rest))
        }
        if let rest = remainder(after: "hex ", in: input) {
            guard let number = Int(rest, radix: 10) else { return local("Invalid decimal integer") }
            return local(number < 0 ? "-0x" + String(-number, radix: 16) : "0x" + String(number, radix: 16))
        }
        if let rest = remainder(after: "bin ", in: input) {
            guard let number = Int(rest, radix: 10) else { return local("Invalid decimal integer") }
            return local(number < 0 ? "-0b" + String(-number, radix: 2) : "0b" + String(number, radix: 2))
        }
        if let rest = remainder(after: "dec ", in: input) {
            return local(Self.parseRadixToDecimal(rest))
        }
        if let rest = remainder(after: "epoch ", in: input) ?? remainder(after: "unix ", in: input) {
            guard let seconds = Double(rest), seconds.isFinite else {
                return local("Invalid Unix timestamp")
            }
            return local(Self.formatDate(Date(timeIntervalSince1970: seconds)))
        }
        return nil
    }

    // MARK: - Helpers

    private func local(_ output: String, action: CommandAction = .none) -> CommandResult {
        CommandResult(output: output, handledLocally: true, action: action)
    }

    /// Locale-safe, Unicode-safe case-insensitive anchored prefix match.
    /// Slices `input` using the matched range rather than dropping `prefix.count`
    /// characters from a lowercased copy (which breaks on characters like `İ`).
    private func remainder(after prefix: String, in input: String) -> String? {
        guard let range = input.range(of: prefix, options: [.anchored, .caseInsensitive]) else {
            return nil
        }
        let trimmed = input[range.upperBound...].trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Parse `"<n>% of <m>"` (e.g. `20% of 80`) -> n percent of m.
    static func percentage(of input: String) -> Double? {
        let lowered = input.lowercased()
        guard let range = lowered.range(of: "% of ") else { return nil }
        let lhs = lowered[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let rhs = lowered[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let percent = plainDecimal(lhs), let base = plainDecimal(rhs) else { return nil }
        let value = percent / 100 * base
        return value.isFinite ? value : nil
    }

    /// Offline unit conversions: `convert 100 c to f`, `convert 5 mi to km`, etc.
    static func parseConversion(_ input: String) -> String? {
        guard let range = input.range(of: "convert ", options: [.anchored, .caseInsensitive]) else {
            return nil
        }
        let body = input[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let parts = body.split(separator: " ", omittingEmptySubsequences: true).map { String($0) }
        guard parts.count == 4, parts[2].lowercased() == "to", let value = plainDecimal(parts[0]) else {
            return nil
        }
        let from = parts[1].lowercased()
        let to = parts[3].lowercased()
        guard let converted = convert(value, from: from, to: to), converted.isFinite else {
            return nil
        }
        return "\(format(converted)) \(to)"
    }

    private static func convert(_ value: Double, from: String, to: String) -> Double? {
        if from == to { return value }
        if let temp = convertTemperature(value, from: from, to: to) {
            return temp
        }
        let families: [[String: Double]] = [
            // Length (meters)
            ["mm": 0.001, "cm": 0.01, "m": 1, "km": 1000, "in": 0.0254, "ft": 0.3048, "yd": 0.9144, "mi": 1609.344],
            // Mass (kilograms)
            ["mg": 0.000001, "g": 0.001, "kg": 1, "oz": 0.028349523125, "lb": 0.45359237, "lbs": 0.45359237],
            // Data (decimal bytes)
            ["b": 1, "kb": 1_000, "mb": 1_000_000, "gb": 1_000_000_000, "tb": 1_000_000_000_000],
            // Time (seconds)
            ["ms": 0.001, "s": 1, "sec": 1, "min": 60, "h": 3600, "hr": 3600, "d": 86_400, "day": 86_400]
        ]
        for table in families {
            if let fromFactor = table[from], let toFactor = table[to] {
                return (value * fromFactor) / toFactor
            }
        }
        return nil
    }

    private static func convertTemperature(_ value: Double, from: String, to: String) -> Double? {
        let celsius: Double
        switch from {
        case "c": celsius = value
        case "f": celsius = (value - 32) * 5 / 9
        case "k": celsius = value - 273.15
        default: return nil
        }
        switch to {
        case "c": return celsius
        case "f": return celsius * 9 / 5 + 32
        case "k": return celsius + 273.15
        default: return nil
        }
    }

    private static func slugify(_ input: String) -> String {
        let folded = input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        var result = ""
        var lastWasDash = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        if result.hasSuffix("-") { result.removeLast() }
        return result
    }

    private static func prettyJSON(_ input: String) -> String {
        guard let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              JSONSerialization.isValidJSONObject(object),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys]
              ),
              let text = String(data: pretty, encoding: .utf8)
        else {
            return "Invalid JSON"
        }
        return text
    }

    private static func parseRadixToDecimal(_ raw: String) -> String {
        let text = raw.lowercased()
        let negative = text.hasPrefix("-")
        let body = negative ? String(text.dropFirst()) : text
        let parsed: Int?
        if body.hasPrefix("0x") {
            parsed = Int(body.dropFirst(2), radix: 16)
        } else if body.hasPrefix("0b") {
            parsed = Int(body.dropFirst(2), radix: 2)
        } else if body.hasPrefix("0o") {
            parsed = Int(body.dropFirst(2), radix: 8)
        } else {
            parsed = Int(body, radix: 16)
        }
        guard let number = parsed else { return "Use 0x (hex), 0b (bin), or 0o (oct)" }
        return String(negative ? -number : number)
    }

    /// Parse a plain decimal number: optional leading minus, ASCII digits, and at
    /// most one fractional point. Rejects scientific/hex floats and inf/nan so
    /// those fall through to the AI endpoint.
    private static func plainDecimal(_ string: String) -> Double? {
        guard !string.isEmpty else { return nil }
        var sawDigit = false
        var sawDot = false
        for (offset, char) in string.enumerated() {
            if char == "-" {
                if offset != 0 { return nil }
            } else if char == "." {
                if sawDot { return nil }
                sawDot = true
            } else if char.isASCII, char.isNumber {
                sawDigit = true
            } else {
                return nil
            }
        }
        return sawDigit ? Double(string) : nil
    }

    /// Format a numeric result using POSIX `.` decimal separator, thread-safely
    /// without allocating or mutating a `NumberFormatter`.
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return String(value) }
        if value == 0 { return "0" }
        if value.rounded() == value && abs(value) < 1e15 {
            return String(Int(value))
        }
        var text = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    static let helpText = """
    Local: math (2+2, 2^8, pi), 20% of 80, timer 10m coffee, convert 100 c to f, \
    count/wc, upper/lower, reverse, slug, base64/unbase64, urlencode/urldecode, \
    json, uuid, hex/bin/dec, epoch, date, play/pause/next/prev/mute, game mode, settings, clear shelf
    """

    private static let dateLock = NSLock()
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static func formatDate(_ date: Date) -> String {
        dateLock.lock()
        defer { dateLock.unlock() }
        return dateFormatter.string(from: date)
    }
}
