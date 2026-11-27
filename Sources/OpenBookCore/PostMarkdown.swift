import Foundation

public struct PostMention: Hashable, Sendable {
    public let username: String
    public let domain: String
    public var handle: String { "@\(username)@\(domain)" }

    func matches(_ profile: PersonReference) -> Bool {
        username.lowercased() == profile.personUsername.lowercased() &&
            domain.lowercased() == profile.personDomain.lowercased()
    }
}

/// Presents Markdown blocks or literal text with in-app navigation links.
public struct PostMarkdown: Sendable {
    public enum Destination: Hashable, Sendable {
        case mention(PostMention)
        case hashtag(PostHashtag)
    }

    public struct Block: Identifiable, Sendable {
        public enum Kind: Equatable, Sendable {
            case paragraph, heading(Int), code, rule
        }
        public let id: Int
        public let kind: Kind
        public let text: AttributedString
        public let listDepth: Int
        public let listMarker: String?
        public let isQuote: Bool
    }

    public let blocks: [Block]
    public let destinations: [URL: Destination]

    private static let navigationPattern: NSRegularExpression = {
        let beforeMention = #"(?<![\p{L}\p{M}\p{N}_@/+.-])"#
        let username = #"[\p{L}\p{N}_][\p{L}\p{M}\p{N}_.-]*"#
        let domainLabel = #"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"#
        let afterMention = #"(?![\p{L}\p{M}\p{N}_@/-]|\.+[\p{L}\p{M}\p{N}_@-]|:[0-9])"#
        let mention = beforeMention + "@(?<username>\(username))@(?<domain>\(domainLabel)(?:\\.\(domainLabel))*)" + afterMention
        let beforeTag = #"(?<![\p{L}\p{M}\p{N}_/#&;])"#
        let afterTag = #"(?![\p{L}\p{M}\p{N}_])"#
        let hashtag = beforeTag + "#(?<tag>\(PostHashtag.namePattern))" + afterTag
        return try! NSRegularExpression(pattern: mention + "|" + hashtag)
    }()
    private static let linkDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    public init(plainText source: String) {
        var text = AttributedString(source)
        var destinations: [URL: Destination] = [:]
        let webLinks = Self.linkDetector.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match -> NSRange? in
            guard let scheme = match.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            return match.range
        }
        Self.addNavigationLinks(to: &text, destinations: &destinations, excluding: webLinks)
        self.blocks = [Block(id: 0, kind: .paragraph, text: text, listDepth: 0, listMarker: nil, isQuote: false)]
        self.destinations = destinations
    }

    public init(_ source: String, baseURL: URL? = nil) {
        let parsed = (try? AttributedString(markdown: source, options: .init(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        ), baseURL: baseURL)) ?? AttributedString(source)
        var blocks: [Block] = []
        var destinations: [URL: Destination] = [:]
        var seenItems: Set<Int> = []
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            let kind: Block.Kind
            switch components.first?.kind {
            case .header(let level): kind = .heading(level)
            case .codeBlock: kind = .code
            case .thematicBreak: kind = .rule
            default: kind = .paragraph
            }
            var marker: String?
            let depth = components.filter {
                switch $0.kind { case .orderedList, .unorderedList: return true; default: return false }
            }.count
            if let index = components.firstIndex(where: {
                if case .listItem = $0.kind { return true }; return false
            }), case .listItem(let ordinal) = components[index].kind,
               seenItems.insert(components[index].identity).inserted {
                let ordered = components.dropFirst(index + 1).first?.kind == .orderedList
                marker = ordered ? "\(ordinal)." : "•"
            }
            var text = AttributedString(parsed[range])
            // Keep social-post line breaks, including CommonMark soft breaks.
            for run in Array(text.runs).reversed() where run.inlinePresentationIntent?.contains(.softBreak) == true {
                text.replaceSubrange(run.range, with: AttributedString("\n"))
            }
            for run in Array(text.runs) {
                if let link = run.link {
                    // The automatic email detector also matches the tail of @user@domain.
                    // Keep the complete handle available for mention detection.
                    let followsAt = run.range.lowerBound != text.startIndex &&
                        text.characters[text.characters.index(before: run.range.lowerBound)] == "@"
                    if !Self.allows(link) || (link.scheme?.lowercased() == "mailto" && followsAt) {
                        text[run.range].link = nil
                    }
                }
                // Markdown images keep readable alt text and an explicit link. Attachments
                // remain the app's image presentation; parsing never fetches remote content.
                if let image = run.imageURL, kind != .code, Self.allows(image), text[run.range].link == nil {
                    text[run.range].link = image
                }
            }
            text.presentationIntent = nil
            if kind != .code { Self.addNavigationLinks(to: &text, destinations: &destinations) }
            text.imageURL = nil
            blocks.append(Block(id: blocks.count, kind: kind, text: text, listDepth: depth,
                                listMarker: marker, isQuote: components.contains { $0.kind == .blockQuote }))
        }
        self.blocks = blocks
        self.destinations = destinations
    }

    private static func addNavigationLinks(to text: inout AttributedString, destinations: inout [URL: Destination],
                                           excluding excludedRanges: [NSRange] = []) {
        let plain = String(text.characters)
        for match in navigationPattern.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard !excludedRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }),
                  let sourceRange = Range(match.range, in: plain),
                  let range = Range(sourceRange, in: text),
                  let destination = destination(for: match, in: plain),
                  canLink(destination, in: range, of: text),
                  let link = URL(string: "openbook-link:\(destinations.count)") else { continue }
            destinations[link] = destination
            text[range].link = link
        }
    }

    private static func destination(for match: NSTextCheckingResult, in plain: String) -> Destination? {
        if let tagRange = Range(match.range(withName: "tag"), in: plain), let tag = PostHashtag(String(plain[tagRange])) {
            return .hashtag(tag)
        }
        guard let username = Range(match.range(withName: "username"), in: plain),
              let domain = Range(match.range(withName: "domain"), in: plain) else { return nil }
        return .mention(PostMention(username: String(plain[username]), domain: String(plain[domain])))
    }

    private static func canLink(_ destination: Destination, in range: Range<AttributedString.Index>, of text: AttributedString) -> Bool {
        let runs = text[range].runs
        guard !runs.contains(where: { $0.imageURL != nil || $0.inlinePresentationIntent?.contains(.code) == true }) else { return false }
        guard runs.contains(where: { $0.link != nil }) else { return true }
        // Imported hashtag links may have a pure #tag label. Keep longer labels and media links as authored.
        guard case .hashtag = destination else { return false }
        return text.runs[\.link].contains { link, linkedRange in
            linkedRange == range && ["http", "https"].contains(link?.scheme?.lowercased() ?? "")
        }
    }

    public static func allows(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        switch scheme {
        case "https", "http": return url.host != nil && url.user == nil && url.password == nil
        case "mailto": return URLComponents(string: url.absoluteString)?.path.isEmpty == false
        default: return false
        }
    }
}
