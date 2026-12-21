import Foundation

/// The "What's new" lines for a version, read from the website's update feed
/// (a Sparkle appcast). The notes are whatever was entered with "add as
/// update", so the app never carries a hard-coded list.
public enum ReleaseNotes {
    /// Plain-text lines of `version`'s notes: its `<li>`s, or the whole
    /// description as one line when it has no list. `nil` when the feed has no
    /// item for exactly that version.
    public static func items(inAppcast xml: String, version: String) -> [String]? {
        for item in matches(of: "<item>([\\s\\S]*?)</item>", in: xml) {
            guard firstMatch(of: "<sparkle:version>\\s*([^<]*?)\\s*</sparkle:version>", in: item) == version else { continue }
            var description = firstMatch(of: "<description>([\\s\\S]*?)</description>", in: item) ?? ""
            if let cdata = firstMatch(of: "<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>", in: description) {
                description = cdata
            }
            // The website heads every note with "What's new in …", which the
            // banner already says.
            description = description.replacingOccurrences(
                of: "<h[1-6]\\b[^>]*>[\\s\\S]*?</h[1-6]>", with: "", options: .regularExpression)
            let listItems = matches(of: "<li\\b[^>]*>([\\s\\S]*?)</li>", in: description)
            // Without a list, each paragraph or line break starts a new line.
            let pieces = listItems.isEmpty ? paragraphs(in: description) : listItems
            return pieces.map(plainText).filter { !$0.isEmpty }
        }
        return nil
    }

    /// Notes show once, after an update. A fresh install (nothing handled yet)
    /// has nothing that is "new" to its user.
    public static func shouldShow(current: String, handled: String?) -> Bool {
        guard let handled else { return false }
        return handled != current
    }

    private static func paragraphs(in html: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "</p>|<br\\s*/?>", options: .caseInsensitive) else { return [html] }
        let marked = regex.stringByReplacingMatches(in: html, range: NSRange(html.startIndex..., in: html), withTemplate: "\u{1F}")
        return marked.components(separatedBy: "\u{1F}")
    }

    /// Tags become spaces, so `<b>Keys</b>-<i>new</i>` and `a<br>b` keep their
    /// words apart; the whitespace collapse below tidies the extra spaces.
    private static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        // `&amp;` last, so "&amp;lt;" stays the literal text "&lt;".
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
                                    ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(of pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func firstMatch(of pattern: String, in text: String) -> String? {
        matches(of: pattern, in: text).first
    }
}
