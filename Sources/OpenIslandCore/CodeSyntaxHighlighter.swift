import Foundation

// MARK: - Accessibility URL Helper

public enum AccessibilitySettingsGuide {
    public static let privacyAccessibilityURLString =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    public static var privacyAccessibilityURL: URL? {
        URL(string: privacyAccessibilityURLString)
    }
}

// MARK: - Lightweight Fenced Code Tokenizer

public enum CodeTokenKind: String, Codable, Sendable, Equatable {
    case plain
    case keyword
    case string
    case comment
    case number
    case typeName
}

public struct CodeHighlightSpan: Sendable, Equatable {
    public let text: String
    public let kind: CodeTokenKind

    public init(text: String, kind: CodeTokenKind) {
        self.text = text
        self.kind = kind
    }
}

public enum CodeSyntaxTokenizer {
    private static let displayNames: [String: String] = [
        "swift": "Swift",
        "ts": "TypeScript",
        "typescript": "TypeScript",
        "tsx": "TSX",
        "js": "JavaScript",
        "javascript": "JavaScript",
        "jsx": "JSX",
        "py": "Python",
        "python": "Python",
        "json": "JSON",
        "jsonc": "JSON",
        "bash": "Bash",
        "sh": "Shell",
        "zsh": "Zsh",
        "shell": "Shell",
        "rs": "Rust",
        "rust": "Rust",
        "go": "Go",
        "golang": "Go",
        "sql": "SQL",
        "yaml": "YAML",
        "yml": "YAML",
        "toml": "TOML",
        "md": "Markdown",
        "markdown": "Markdown",
        "diff": "Diff",
        "html": "HTML",
        "css": "CSS",
    ]

    private static let sharedKeywords: Set<String> = [
        "if", "else", "elif", "switch", "case", "default", "for", "while", "do",
        "break", "continue", "return", "yield", "in", "of", "as", "is", "where",
        "import", "from", "export", "package", "module", "using", "use",
        "func", "fn", "def", "function", "lambda", "async", "await", "try",
        "catch", "except", "finally", "throw", "throws", "rethrows", "defer",
        "let", "var", "const", "val", "mut", "struct", "class", "enum",
        "protocol", "interface", "trait", "impl", "extension", "type", "typealias",
        "public", "private", "internal", "fileprivate", "open", "pub", "static",
        "final", "override", "mutating", "nonisolated", "actor", "init", "deinit",
        "guard", "self", "Self", "this", "super", "true", "false", "nil", "null",
        "none", "None", "True", "False", "undefined", "with", "pass", "raise",
        "select", "SELECT", "FROM", "WHERE", "JOIN", "LEFT", "RIGHT", "INNER",
        "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "CREATE", "TABLE",
        "ORDER", "BY", "GROUP", "LIMIT", "AND", "OR", "NOT", "NULL", "AS",
    ]

    private static let hashCommentLanguages: Set<String> = [
        "py", "python", "bash", "sh", "zsh", "shell", "yaml", "yml", "toml", "ruby", "rb", "perl"
    ]

    public static func normalizedLanguageTag(_ rawLanguage: String?) -> String {
        guard let rawLanguage else { return "" }
        let trimmed = rawLanguage
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace || $0 == "{" })
            .first
            .map(String.init) ?? ""
        return trimmed.lowercased()
    }

    public static func displayLanguageName(for rawLanguage: String?) -> String {
        let normalized = normalizedLanguageTag(rawLanguage)
        guard !normalized.isEmpty else { return "Code" }
        return displayNames[normalized] ?? normalized.uppercased()
    }

    public static func tokenize(_ source: String, language: String?) -> [CodeHighlightSpan] {
        guard !source.isEmpty else { return [] }

        let lang = normalizedLanguageTag(language)
        let supportsHashComments = hashCommentLanguages.contains(lang) || lang.isEmpty
        let supportsDashComments = (lang == "sql")

        var spans: [CodeHighlightSpan] = []
        var idx = source.startIndex

        func appendSpan(_ text: String, kind: CodeTokenKind) {
            guard !text.isEmpty else { return }
            if kind == .plain, let last = spans.last, last.kind == .plain {
                spans[spans.count - 1] = CodeHighlightSpan(text: last.text + text, kind: .plain)
            } else {
                spans.append(CodeHighlightSpan(text: text, kind: kind))
            }
        }

        while idx < source.endIndex {
            let ch = source[idx]
            let nextIdx = source.index(after: idx)

            // 1. Line comment: // or # or --
            if ch == "/", nextIdx < source.endIndex, source[nextIdx] == "/" {
                let end = source[idx...].firstIndex(of: "\n") ?? source.endIndex
                appendSpan(String(source[idx..<end]), kind: .comment)
                idx = end
                continue
            }

            if ch == "#", supportsHashComments {
                let end = source[idx...].firstIndex(of: "\n") ?? source.endIndex
                appendSpan(String(source[idx..<end]), kind: .comment)
                idx = end
                continue
            }

            if ch == "-", supportsDashComments, nextIdx < source.endIndex, source[nextIdx] == "-" {
                let end = source[idx...].firstIndex(of: "\n") ?? source.endIndex
                appendSpan(String(source[idx..<end]), kind: .comment)
                idx = end
                continue
            }

            // 2. Block comment: /* ... */
            if ch == "/", nextIdx < source.endIndex, source[nextIdx] == "*" {
                var scan = source.index(after: nextIdx)
                while scan < source.endIndex {
                    let scanNext = source.index(after: scan)
                    if source[scan] == "*", scanNext < source.endIndex, source[scanNext] == "/" {
                        scan = source.index(after: scanNext)
                        break
                    }
                    scan = scanNext
                }
                appendSpan(String(source[idx..<scan]), kind: .comment)
                idx = scan
                continue
            }

            // 3. String literal: "...", '...', `...`
            if ch == "\"" || ch == "'" || ch == "`" {
                var scan = nextIdx
                var escaped = false
                while scan < source.endIndex {
                    let cur = source[scan]
                    scan = source.index(after: scan)
                    if escaped {
                        escaped = false
                        continue
                    }
                    if cur == "\\" {
                        escaped = true
                        continue
                    }
                    if cur == ch {
                        break
                    }
                    if cur == "\n" && ch != "`" {
                        break
                    }
                }
                appendSpan(String(source[idx..<scan]), kind: .string)
                idx = scan
                continue
            }

            // 4. Attribute / Decorator: @Identifier
            if ch == "@", nextIdx < source.endIndex, isIdentifierStart(source[nextIdx]) {
                var scan = source.index(after: nextIdx)
                while scan < source.endIndex, isIdentifierContinue(source[scan]) {
                    scan = source.index(after: scan)
                }
                appendSpan(String(source[idx..<scan]), kind: .keyword)
                idx = scan
                continue
            }

            // 5. Numeric literal (not immediately preceded by identifier letter)
            if ch.isNumber {
                var scan = nextIdx
                while scan < source.endIndex {
                    let cur = source[scan]
                    if cur.isHexDigit || cur == "x" || cur == "X" || cur == "b" || cur == "o" || cur == "_" || cur == "." {
                        scan = source.index(after: scan)
                    } else {
                        break
                    }
                }
                appendSpan(String(source[idx..<scan]), kind: .number)
                idx = scan
                continue
            }

            // 6. Identifier / Keyword / PascalCase Type
            if isIdentifierStart(ch) {
                var scan = nextIdx
                while scan < source.endIndex, isIdentifierContinue(source[scan]) {
                    scan = source.index(after: scan)
                }
                let word = String(source[idx..<scan])
                let kind: CodeTokenKind
                if sharedKeywords.contains(word) {
                    kind = .keyword
                } else if lang == "json" || lang == "jsonc" {
                    // Check if followed by whitespace + ':' to highlight JSON keys softly as typeName
                    var lookahead = scan
                    while lookahead < source.endIndex && (source[lookahead] == " " || source[lookahead] == "\t") {
                        lookahead = source.index(after: lookahead)
                    }
                    kind = (lookahead < source.endIndex && source[lookahead] == ":") ? .typeName : .plain
                } else if let first = word.first, first.isUppercase, word.dropFirst().contains(where: \.isLowercase) {
                    kind = .typeName
                } else {
                    kind = .plain
                }
                appendSpan(word, kind: kind)
                idx = scan
                continue
            }

            // 7. Plain character
            appendSpan(String(ch), kind: .plain)
            idx = nextIdx
        }

        return spans
    }

    private static func isIdentifierStart(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter
    }

    private static func isIdentifierContinue(_ ch: Character) -> Bool {
        ch == "_" || ch.isLetter || ch.isNumber
    }
}
