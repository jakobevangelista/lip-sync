import Foundation

/// Fast, deterministic post-transcription cleanup (0 ms, no network or external models).
public enum TextCleanup {
    /// Applies custom dictionary replacements and optional light filler/stutter cleanup.
    public static func clean(
        _ raw: String,
        mode: TranscriptCleanupMode,
        replacements: [WordReplacement] = [],
        appendTrailingSpace: Bool = false
    ) -> String {
        var text = AudioUtils.formatTranscript(raw, appendTrailingSpace: false)
        guard !text.isEmpty else { return "" }

        if mode == .light {
            text = stripFillers(text)
            text = collapseImmediateStutters(text)
            text = normalizePunctuationAndSpacing(text)
        }

        text = applyReplacements(text, replacements: replacements)
        text = normalizePunctuationAndSpacing(text)

        guard !text.isEmpty else { return "" }
        if appendTrailingSpace {
            text.append(" ")
        }
        return text
    }

    /// Applies only custom dictionary replacements and spacing cleanup (used after LLM rewrite).
    public static func finalize(
        _ text: String,
        replacements: [WordReplacement] = [],
        appendTrailingSpace: Bool = false
    ) -> String {
        var cleaned = AudioUtils.formatTranscript(text, appendTrailingSpace: false)
        guard !cleaned.isEmpty else { return "" }
        cleaned = applyReplacements(cleaned, replacements: replacements)
        cleaned = normalizePunctuationAndSpacing(cleaned)
        guard !cleaned.isEmpty else { return "" }
        if appendTrailingSpace {
            cleaned.append(" ")
        }
        return cleaned
    }

    /// Removes standalone filler interjections (`um`, `uh`, `uhm`, `erm`, `hmm`) while preserving
    /// normal words and keeping sentence capitalization clean.
    public static func stripFillers(_ input: String) -> String {
        var text = input

        // Parenthetical mid-sentence fillers wrapped in commas ("in, uh, T3 Code" -> "in T3 Code").
        let parentheticalPattern = #"(?i),\s*(?:u+m+|u+h+m*|e+r+m*|h+m+)\s*,(?=\s|$)"#
        if let regex = try? NSRegularExpression(pattern: parentheticalPattern) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        // Start-of-sentence or standalone fillers followed by optional comma/ellipsis.
        let pattern = #"(?i)(?:(?<=^)|(?<=[\s(\["]))(?:u+m+|u+h+m*|e+r+m*|h+m+)(?:[,\.\.\.]+)?(?=$|[\s\)\]"?!;:])"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }

        // Fix capitalization if a leading filler was removed (e.g. "Um, this works" -> "This works").
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, first.isLowercase, input.first?.isUppercase == true {
            text = first.uppercased() + text.dropFirst()
        }

        return text
    }

    /// Collapses immediate word stutters like "I I think" -> "I think" or "the, the" -> "the".
    public static func collapseImmediateStutters(_ input: String) -> String {
        let pattern = #"(?i)\b([A-Za-z']{1,20})(?:,\s*|\s+)\1\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return input
        }
        var current = input
        // Repeat up to 3 times to collapse triple stutters ("I I I think").
        for _ in 0..<3 {
            let range = NSRange(current.startIndex..<current.endIndex, in: current)
            let next = regex.stringByReplacingMatches(in: current, range: range, withTemplate: "$1")
            if next == current { break }
            current = next
        }
        return current
    }

    /// Applies case-insensitive whole-word/phrase replacements in user-defined order.
    public static func applyReplacements(
        _ input: String,
        replacements: [WordReplacement]
    ) -> String {
        var result = input
        for rule in replacements {
            let needle = rule.from.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: needle)
            let pattern = "(?i)(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let escapedTemplate = NSRegularExpression.escapedTemplate(for: rule.to)
            result = regex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: escapedTemplate
            )
        }
        return result
    }

    public static func normalizePunctuationAndSpacing(_ input: String) -> String {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // Remove spaces before punctuation caused by deleted fillers ("Hello , world" -> "Hello, world").
        if let beforePunct = try? NSRegularExpression(pattern: #"\s+([,.;:!?])"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = beforePunct.stringByReplacingMatches(in: text, range: range, withTemplate: "$1")
        }

        // Collapse duplicate commas/spaces (e.g. ", , " -> ", ").
        if let dupComma = try? NSRegularExpression(pattern: #",\s*,+"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = dupComma.stringByReplacingMatches(in: text, range: range, withTemplate: ",")
        }

        // Strip stray leading punctuation if a sentence-opening filler left ", " behind.
        while let first = text.first, first == "," || first == ";" || first == ":" {
            text.removeFirst()
            text = text.trimmingCharacters(in: .whitespaces)
        }

        // Collapse multiple spaces (preserving newlines).
        if let multiSpace = try? NSRegularExpression(pattern: #"[ \t]{2,}"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = multiSpace.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        }

        // Capitalize first letter after sentence-ending punctuation if filler removal exposed lowercase.
        if let afterSentence = try? NSRegularExpression(pattern: #"([.!?]\s+)([a-z])"#) {
            let nsText = text as NSString
            let matches = afterSentence.matches(
                in: text,
                range: NSRange(location: 0, length: nsText.length)
            )
            var mutable = text
            for match in matches.reversed() {
                if let letterRange = Range(match.range(at: 2), in: mutable) {
                    mutable.replaceSubrange(letterRange, with: mutable[letterRange].uppercased())
                }
            }
            text = mutable
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
