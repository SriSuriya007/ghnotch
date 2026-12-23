import Foundation

/// A safe, crash-free arithmetic evaluator for the command bar.
///
/// Supports `+ - * / ^ %`, parentheses, unary `+`/`-`, decimals, and constants
/// (`pi`, `e`). Enforces a recursion-depth ceiling so deeply nested input like
/// `"((((...))))"` cannot overflow the stack. Returns `nil` on any malformed
/// input instead of raising — unlike `NSExpression`, which can throw
/// Objective-C exceptions that Swift cannot catch.
enum ArithmeticEvaluator {

    /// Maximum parenthesis / unary-operator nesting depth.
    static let maxDepth = 64

    /// Evaluate `input`, returning the numeric result or `nil` if it is not a
    /// well-formed arithmetic expression (or evaluates to a non-finite value,
    /// e.g. division by zero).
    static func evaluate(_ input: String) -> Double? {
        var parser = Parser(input)
        guard let value = parser.parseExpression(depth: 0) else { return nil }
        guard parser.isAtEnd else { return nil }
        return value.isFinite ? value : nil
    }

    private struct Parser {
        private let characters: [Character]
        private var position = 0

        init(_ input: String) {
            characters = Array(input)
        }

        mutating func parseExpression(depth: Int) -> Double? {
            guard depth <= ArithmeticEvaluator.maxDepth else { return nil }
            guard var result = parseTerm(depth: depth) else { return nil }
            while let op = peekOperator(in: ["+", "-"]) {
                advance()
                guard let rhs = parseTerm(depth: depth) else { return nil }
                result = op == "+" ? result + rhs : result - rhs
            }
            return result
        }

        private mutating func parseTerm(depth: Int) -> Double? {
            guard var result = parsePower(depth: depth) else { return nil }
            while let op = peekOperator(in: ["*", "/", "%"]) {
                advance()
                guard let rhs = parsePower(depth: depth) else { return nil }
                switch op {
                case "*": result *= rhs
                case "/": result /= rhs
                default: result = result.truncatingRemainder(dividingBy: rhs)
                }
            }
            return result
        }

        private mutating func parsePower(depth: Int) -> Double? {
            guard let base = parseFactor(depth: depth) else { return nil }
            if peekOperator(in: ["^"]) != nil {
                advance()
                guard let exponent = parsePower(depth: depth + 1) else { return nil }
                return pow(base, exponent)
            }
            return base
        }

        private mutating func parseFactor(depth: Int) -> Double? {
            guard depth <= ArithmeticEvaluator.maxDepth else { return nil }
            skipSpaces()
            guard let char = current else { return nil }

            if char == "-" {
                advance()
                guard let value = parseFactor(depth: depth + 1) else { return nil }
                return -value
            }
            if char == "+" {
                advance()
                return parseFactor(depth: depth + 1)
            }
            if char == "(" {
                advance()
                guard let value = parseExpression(depth: depth + 1) else { return nil }
                skipSpaces()
                guard current == ")" else { return nil }
                advance()
                return value
            }
            if let constant = parseConstant() {
                return constant
            }
            return parseNumber()
        }

        private mutating func parseConstant() -> Double? {
            skipSpaces()
            let remaining = characters.count - position
            if remaining >= 2,
               characters[position].lowercased() == "p",
               characters[position + 1].lowercased() == "i",
               !isIdentifierChar(at: position + 2) {
                position += 2
                return Double.pi
            }
            if remaining >= 1,
               characters[position].lowercased() == "e",
               !isIdentifierChar(at: position + 1) {
                position += 1
                return M_E
            }
            return nil
        }

        private func isIdentifierChar(at index: Int) -> Bool {
            guard index < characters.count else { return false }
            let char = characters[index]
            return char.isLetter || char.isNumber || char == "_"
        }

        private mutating func parseNumber() -> Double? {
            skipSpaces()
            var digits = ""
            var seenDot = false
            while let char = current {
                if char.isNumber {
                    digits.append(char)
                    advance()
                } else if char == "." && !seenDot {
                    seenDot = true
                    digits.append(char)
                    advance()
                } else {
                    break
                }
            }
            return Double(digits)
        }

        // MARK: - Cursor helpers

        var isAtEnd: Bool {
            mutating get {
                skipSpaces()
                return position >= characters.count
            }
        }

        private var current: Character? {
            position < characters.count ? characters[position] : nil
        }

        private mutating func advance() {
            position += 1
        }

        private mutating func skipSpaces() {
            while let char = current, char == " " || char == "\t" {
                advance()
            }
        }

        private mutating func peekOperator(in operators: Set<Character>) -> Character? {
            skipSpaces()
            guard let char = current, operators.contains(char) else { return nil }
            return char
        }
    }
}
