import XCTest

/// Looks at a page as a finger does: controls that lie over one another, reach out of the screen, are covered by a bar or are squeezed to nothing. Every picture of
/// the tours comes with the list (`<name>.layout.txt` beside it in `SCREENSHOT_DIR`); `LayoutTests` lets none of them pass.
enum LayoutCheck {
    struct Finding: CustomStringConvertible {
        let kind: String
        let what: String
        /// A row that scrolls below a bar or below the round "+" is no mistake.
        var isWrong: Bool { kind == "OVERLAP" || kind == "OUT OF THE SCREEN" }
        var description: String { "\(kind): \(what)" }
    }

    private struct Control {
        let path: [Int]
        let type: XCUIElement.ElementType
        let name: String
        let frame: CGRect
        /// The part of it that is seen: what scrolls ends at the edge of its view (a row of chips that scrolls across, beside another column).
        let seen: CGRect
        /// In a bar or floating over the page (the "+"), not in what scrolls.
        let isFixed: Bool
        /// In a view that may scroll across (the board, the strip of tasks above the day): the edge of the screen cuts it.
        let isInStrip: Bool

        func isInside(_ other: Control) -> Bool { path.count > other.path.count && path.starts(with: other.path) }
    }

    private static let controls: Set<XCUIElement.ElementType> = [.button, .switch, .toggle, .textField, .secureTextField, .textView, .searchField, .segmentedControl,
                                                                 .slider, .stepper, .popUpButton, .menuButton, .link, .datePicker, .picker]
    private static let scrolls: Set<XCUIElement.ElementType> = [.scrollView, .table, .collectionView]
    /// iOS's own: the keyboard, the wheels.
    private static let ignored: Set<XCUIElement.ElementType> = [.keyboard, .key, .pickerWheel, .statusBar, .touchBar]

    static func findings(in app: XCUIApplication) throws -> [Finding] {
        let root = try app.snapshot()
        let screen = root.frame
        // a question lies over everything: only its own buttons count
        let shown = first(.alert, in: root) ?? root
        var found: [Control] = []
        var texts: [Control] = []
        func walk(_ element: XCUIElementSnapshot, _ path: [Int], _ scrolls: Bool, _ strip: Bool, _ clip: CGRect) {
            // the buttons of the tab bar reach into one another by themselves
            guard !ignored.contains(element.elementType), element.elementType != .tabBar else { return }
            let isScroll = Self.scrolls.contains(element.elementType)
            let clip = isScroll ? clip.intersection(element.frame) : clip
            let frame = element.frame
            if frame.width > 0, frame.height > 0, clip.intersects(frame) {
                let name = [element.identifier, element.label, element.value as? String ?? ""].filter { !$0.isEmpty }.joined(separator: "|").prefix(70)
                let one = Control(path: path, type: element.elementType, name: "\(Self.word(element.elementType)) “\(name)” \(Self.text(frame))", frame: frame,
                                  seen: frame.intersection(clip), isFixed: !scrolls, isInStrip: strip)
                if controls.contains(element.elementType) { found.append(one) } else if element.elementType == .staticText, !element.label.isEmpty { texts.append(one) }
            }
            for (index, child) in element.children.enumerated() { walk(child, path + [index], scrolls || isScroll, strip || element.elementType == .scrollView, clip) }
        }
        walk(shown, [], false, false, screen)

        var result: [Finding] = []
        for (index, one) in found.enumerated() {
            for other in found[(index + 1)...] where !one.isInside(other) && !other.isInside(one) && one.frame != other.frame {
                guard let common = overlap(one.seen, other.seen) else { continue }
                let kind = one.isFixed != other.isFixed ? "UNDER A BAR" : "OVERLAP"
                result.append(Finding(kind: kind, what: "\(one.name) × \(other.name) = \(text(common))"))
            }
            for label in texts where !label.isInside(one) && !one.isInside(label) {
                guard let common = overlap(one.seen, label.seen) else { continue }
                // the words of a row lie beside its button in the tree
                if one.frame.insetBy(dx: -1, dy: -1).contains(label.frame), !one.isFixed || label.isFixed { continue }
                let kind = one.isFixed != label.isFixed ? "TEXT UNDER A BAR" : "TEXT"
                result.append(Finding(kind: kind, what: "\(one.name) × \(label.name) = \(text(common))"))
            }
            if !one.isInStrip, one.frame.minX < screen.minX - 2 || one.frame.maxX > screen.maxX + 2 {
                result.append(Finding(kind: "OUT OF THE SCREEN", what: one.name))
            }
            if one.frame.width < 20 || one.frame.height < 16 { result.append(Finding(kind: "TINY", what: one.name)) }
        }
        return result
    }

    private static func first(_ type: XCUIElement.ElementType, in element: XCUIElementSnapshot) -> XCUIElementSnapshot? {
        if element.elementType == type { return element }
        for child in element.children { if let found = first(type, in: child) { return found } }
        return nil
    }

    /// Beside the picture of the tour.
    static func write(_ app: XCUIApplication, _ name: String, to folder: String?) {
        guard let folder, !folder.isEmpty, let findings = try? findings(in: app) else { return }
        try? findings.map(\.description).joined(separator: "\n").write(toFile: folder + "/\(name).layout.txt", atomically: true, encoding: .utf8)
    }

    /// Edges that only touch are none.
    private static func overlap(_ one: CGRect, _ other: CGRect) -> CGRect? {
        let common = one.intersection(other)
        return common.isNull || common.width < 4 || common.height < 4 ? nil : common
    }

    private static func text(_ frame: CGRect) -> String { "[\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height))]" }

    private static func word(_ type: XCUIElement.ElementType) -> String {
        switch type {
        case .button: return "button"
        case .switch, .toggle: return "switch"
        case .textField, .secureTextField, .textView, .searchField: return "field"
        case .segmentedControl: return "segments"
        case .staticText: return "text"
        default: return "control \(type.rawValue)"
        }
    }
}
