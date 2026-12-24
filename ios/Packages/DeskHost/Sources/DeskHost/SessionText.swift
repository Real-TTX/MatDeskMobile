import Foundation

/// Text between the supporter and the person, in a session that can only be watched (Matgate step 17 C, `Mat.Remote.Contracts/Desk/DeskTexts.cs`): a message of its own, not
/// a clipboard. What the supporter sends is shown in QuickDesk and copied when the person taps "Copy"; what the person sends, they typed or pasted there.
public struct SessionText: Codable, Equatable, Identifiable, Sendable {
    /// The sender's own (`isId`). Sent again because no answer came, a text keeps it, and the receiver shows it once.
    public var id: String
    public var text: String
    public var session: String
    /// The supporter it comes from; for one of the person: whom it is meant for.
    public var viewer: String
    /// Since 1970, to the fraction: the files of the bridge keep whole seconds of a Date, and two texts of one second changed places on the page.
    private var time: TimeInterval

    public var at: Date { Date(timeIntervalSince1970: time) }

    public init(id: String = UUID().uuidString.lowercased(), text: String, session: String, viewer: String, at: Date = Date()) {
        self.id = id
        self.text = text
        self.session = session
        self.viewer = viewer
        time = at.timeIntervalSince1970
    }

    /// The longest text, in UTF-16 units: C# and JavaScript count like that.
    public static let maxLength = 10_000
    /// How long to wait for desk.textState before a text counts as not arrived.
    public static let answerTime: TimeInterval = 10
    /// So many texts of the supporter are kept, the newest.
    public static let kept = 20

    /// Why a text is not taken (DeskTextRefusals).
    public static let unsupported = "unsupported", notAccepted = "not_accepted", empty = "empty", tooLong = "too_long", tooMany = "too_many"

    /// It becomes part of a file's name (Bridge.keep): letters, digits and "-", nothing that leads out of the folder.
    public static func isId(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D }
    }

    /// The text as it is shown and copied: line ends are "\n"; control characters (but the tab) and the invisible marks that turn the direction of writing are left out - what a
    /// person reads is what they copy. The server does the same; this is the second guard. (Halves of a surrogate pair, which C# also leaves out, cannot be in a String.)
    public static func clean(_ text: String) -> String {
        var clean = String.UnicodeScalarView()
        var wasReturn = false
        for scalar in text.unicodeScalars {
            defer { wasReturn = scalar == "\r" }
            switch scalar.value {
            case 0x0D: clean.append("\n")
            case 0x0A: if !wasReturn { clean.append(scalar) }
            case 0x09: clean.append(scalar)
            case 0x202A...0x202E, 0x2066...0x2069: break
            default: if scalar.properties.generalCategory != .control { clean.append(scalar) }
            }
        }
        return String(clean)
    }

    /// Why a cleaned text is not sent or shown; nil when it may be.
    public static func refusal(_ clean: String) -> String? {
        if clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return empty }
        return clean.utf16.count > maxLength ? tooLong : nil
    }
}

/// How far the person's last text has come.
public struct SentText: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// On its way: neither the supporter's program nor the server has said anything yet.
        case underWay
        /// The supporter's program has it on its screen.
        case received
        case refused
    }

    public var id: String
    public var state: State
    /// `refused`: SessionText.tooMany …
    public var reason: String?

    public init(id: String, state: State, reason: String? = nil) {
        self.id = id
        self.state = state
        self.reason = reason
    }
}
