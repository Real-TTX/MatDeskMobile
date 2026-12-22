import Foundation

/// Where QuickDesk connects to (MatDeskDesktop `MatDesk.Core/Business/QuickDeskName.cs`): the server, the code of an invitation or of a permanent link, the name of the support.
/// On the desktop the code is in the program's file name (`QuickDesk_<code>.exe`); on the phone it comes in a link `quickdesk://open/<code>` (the server's
/// invitation and permanent-link pages offer it, docs/CONCEPT.md › 3) or by hand. The code is base64url (no padding) of `{"v":1,"u":"https://…","i":"K7Q2","n":"…"}`
/// or with `"l":"<ten characters>"` instead of `i`.
public struct QuickDeskTarget: Equatable, Sendable, Codable {
    public var server: URL
    public var invite: String?
    public var name: String?
    public var link: String?

    public init(server: URL, invite: String? = nil, name: String? = nil, link: String? = nil) {
        self.server = server
        self.invite = invite
        self.name = name
        self.link = link
    }

    /// The code QuickDesk registers with and asks its design for: the permanent link's, else the invitation's.
    public var code: String? { link ?? invite }

    /// The master server: a QuickDesk without a code connects there.
    public static let masterURL = URL(string: "https://desk.matcloud.info")!

    public static let scheme = "quickdesk"
    public static let linkLength = 10
    public static let maxInviteLength = 16
    public static let maxNameLength = 60
    public static let maxLength = 200

    /// `quickdesk://open/<code>`, `quickdesk://open?c=<code>`, a file name `QuickDesk_<code>(.exe)` or the bare code; nil when there is no valid code.
    public static func parse(_ text: String) -> QuickDeskTarget? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count < maxLength + 32 else { return nil }
        if let url = URL(string: trimmed), url.scheme?.lowercased() == scheme {
            if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "c" })?.value {
                return decode(query)
            }
            return decode(url.lastPathComponent)
        }
        if let range = trimmed.range(of: "QuickDesk_", options: .caseInsensitive) {
            var code = String(trimmed[range.upperBound...])
            if let dot = code.lastIndex(of: "."), code.distance(from: dot, to: code.endIndex) <= 5 { code = String(code[..<dot]) }
            return decode(code)
        }
        return decode(trimmed)
    }

    /// The code of a target (QuickDeskName.TryEncode), nil when the server is not one QuickDesk takes.
    public func encode() -> String? {
        guard QuickDeskTarget.isAllowed(server) else { return nil }
        var parts = ["\"v\":1", "\"u\":\(QuickDeskTarget.json(QuickDeskTarget.address(server)))"]
        if let link = QuickDeskTarget.cleanLink(link) { parts.append("\"l\":\(QuickDeskTarget.json(link))") }
        else if let invite = QuickDeskTarget.cleanInvite(invite) { parts.append("\"i\":\(QuickDeskTarget.json(invite))") }
        if let name = QuickDeskTarget.cleanName(name) { parts.append("\"n\":\(QuickDeskTarget.json(name))") }
        return Base64URL.encode(Data("{\(parts.joined(separator: ","))}".utf8))
    }

    public var appLink: URL? { encode().flatMap { URL(string: "\(QuickDeskTarget.scheme)://open/\($0)") } }

    static func decode(_ code: String) -> QuickDeskTarget? {
        guard let data = Base64URL.decode(code),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (object["v"] as? NSNumber)?.intValue == 1,
              let address = object["u"] as? String,
              let server = URL(string: address), isAllowed(server)
        else { return nil }
        let link = cleanLink(object["l"] as? String)
        return QuickDeskTarget(
            server: URL(string: QuickDeskTarget.address(server))!,
            invite: link == nil ? cleanInvite(object["i"] as? String) : nil,
            name: cleanName(object["n"] as? String),
            link: link)
    }

    /// A link of the server for a browser, as people copy it from a chat or a mail: the page of a permanent link (`<server>/q/<ten characters>`) or a download for the PC
    /// (`<server>/desk/quick/<code>/<system>`, Matgate `QuickDeskFiles`). The code in it is the one QuickDesk needs. Nil for every other address.
    public static func web(_ text: String) -> QuickDeskTarget? {
        guard let page = server(typed: text) else { return nil }
        let path = page.path.split(separator: "/").map(String.init), count = path.count
        var found = QuickDeskTarget(server: page)
        // what is in front of the link belongs to the server: it can live below a path
        let own: ArraySlice<String>
        if count >= 2, path[count - 2] == "q", let link = cleanLink(path[count - 1]) {
            found.link = link
            own = path[..<(count - 2)]
        } else if count >= 4, path[count - 4] == "desk", path[count - 3] == "quick", let invite = cleanInvite(path[count - 2]) {
            // an invitation has four characters, a permanent link ten
            found.link = cleanLink(invite)
            found.invite = found.link == nil ? invite : nil
            own = path[..<(count - 4)]
        } else {
            return nil
        }
        var address = URLComponents(url: page, resolvingAgainstBaseURL: false)
        address?.path = own.map { "/" + $0 }.joined()
        guard let server = address?.url else { return nil }
        found.server = server
        return found
    }

    /// The link of the support in what a person pasted: alone, or somewhere in the message it came with - many chats only copy a message as a whole. Nil when there is none;
    /// an address alone is none (`server(typed:)`).
    public static func pasted(_ text: String) -> QuickDeskTarget? {
        ([text] + pieces(text)).lazy.compactMap { parse($0) ?? web($0) }.first
    }

    /// Whether a link of the support is in it that was cut off, for QuickDesk or for a browser. Asked when `pasted` finds none: it is no address, nobody answers there.
    public static func isCut(_ text: String) -> Bool {
        pieces(text).contains { piece in
            if piece.range(of: scheme + ":/", options: .caseInsensitive) != nil { return true }
            let path = server(typed: piece)?.path.split(separator: "/") ?? []
            return path.count >= 2 && ["q", "quick"].contains(path[path.count - 2])
        }
    }

    /// The words of a message as a link can be one of them: from "quickdesk://" or "https://" on, without the marks around it - "(…)", "<…>", the full stop behind it.
    private static func pieces(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { word in
            let start = [scheme + "://", "https://", "http://"].lazy.compactMap { word.range(of: $0, options: .caseInsensitive)?.lowerBound }.first
            let link = word[(start ?? word.startIndex)...].drop { !$0.isLetter && !$0.isNumber }
            let end = link.lastIndex { $0.isLetter || $0.isNumber || "-_/".contains($0) }
            return end.map { String(link[...$0]) } ?? ""
        }
    }

    /// What a person typed as the address of their support ("support.firma.de", "https://…"); nil when it is no address.
    public static func server(typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") { text = "https://" + text }
        // it is an address all the same: only https counts (isAllowed), so it is asked that way
        if text.lowercased().hasPrefix("http://"), let plain = URL(string: text), !isAllowed(plain) { text = "https://" + text.dropFirst("http://".count) }
        guard let url = URL(string: text), isAllowed(url), let host = url.host, host.contains(".") || host == "localhost" || url.port != nil else { return nil }
        return URL(string: address(url))
    }

    /// https, or http on this device itself (the tests), without a user in the address.
    public static func isAllowed(_ server: URL) -> Bool {
        guard let host = server.host, !host.isEmpty, server.user == nil, server.password == nil else { return false }
        switch server.scheme?.lowercased() {
        case "https": return true
        case "http": return host == "localhost" || host == "127.0.0.1" || host == "::1"
        default: return false
        }
    }

    /// scheme://host[:port][/path] without a trailing slash.
    static func address(_ server: URL) -> String {
        var components = URLComponents()
        components.scheme = server.scheme?.lowercased()
        components.host = server.host?.lowercased()
        components.port = server.port
        components.path = server.path.hasSuffix("/") ? String(server.path.dropLast()) : server.path
        return components.string ?? server.absoluteString
    }

    public static func cleanInvite(_ invite: String?) -> String? {
        let code = String((invite ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }).uppercased()
        return (1...maxInviteLength).contains(code.count) ? code : nil
    }

    public static func cleanLink(_ link: String?) -> String? {
        let code = String((link ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber) }).uppercased()
        return code.count == linkLength ? code : nil
    }

    /// A name somebody else chose as it may be shown: no control or formatting characters, white space as single blanks, at most 60 characters.
    public static func cleanName(_ name: String?) -> String? {
        var text = ""
        for scalar in (name ?? "").unicodeScalars {
            if scalar.properties.isWhitespace { text.append(" "); continue }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: continue
            default: text.unicodeScalars.append(scalar)
            }
        }
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.count > maxNameLength { text = String(text.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces) }
        return text.isEmpty ? nil : text
    }

    private static func json(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }
}

public enum Base64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> Data? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var base = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base.count % 4 != 0 { base += "=" }
        return Data(base64Encoded: base)
    }
}
