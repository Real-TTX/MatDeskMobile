import DeskHost
import MatKit
import SwiftUI
import XCTest
@testable import QuickDesk

final class QuickDeskTests: XCTestCase {
    func testTheIdIsShownInThreeGroups() {
        XCTAssertEqual(DeskIdFormat.format("123456789"), "123 456 789")
        XCTAssertEqual(DeskIdFormat.format("12345"), "12345")
    }

    /// VoiceOver made a number of millions of the ID and a word of the password: nobody could read them out on the phone.
    func testIdAndPasswordAreReadCharacterByCharacter() {
        XCTAssertEqual(DeskIdFormat.spelled("123456789"), "1 2 3 4 5 6 7 8 9")
        XCTAssertEqual(DeskIdFormat.spelled("Ab3xYz"), "A b 3 x Y z")
    }

    /// The handshake says "?" for a supporter the server does not name: "? wants to view your screen" looked like a mistake, just in the question.
    func testASupporterWithoutANameIsSomeone() {
        XCTAssertEqual(ViewerName.shown("Anna"), "Anna")
        XCTAssertEqual(ViewerName.shown("?"), String(localized: "Someone"))
        XCTAssertEqual(ViewerName.shown(""), ViewerName.shown("?"))
        XCTAssertNil(ViewerName.known("?"))
        XCTAssertEqual(ViewerName.known("Anna"), "Anna")
    }

    /// As people write numbers; what the phone takes are a plus and digits.
    func testTheNumberOfTheSupportCanBeDialled() {
        XCTAssertEqual(BrandTexts.call("+49 (0) 40 / 123-456")?.absoluteString, "tel:+4940123456", "nobody dials the zero behind a country code")
        XCTAssertEqual(BrandTexts.call("(040) 123 456")?.absoluteString, "tel:040123456")
        XCTAssertNil(BrandTexts.call("+"))
    }

    /// Every upload has a build of its own; without it nobody can say which one runs on a device.
    func testAboutNamesVersionAndBuild() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        XCTAssertEqual(AboutBlock.version, "\(try XCTUnwrap(info["CFBundleShortVersionString"] as? String)) (\(try XCTUnwrap(info["CFBundleVersion"] as? String)))")
        for page in [AboutBlock.privacy, AboutBlock.help, AboutBlock.imprint] { XCTAssertEqual(page.host, "matthix.de") }
    }

    /// iOS shows the extension's texts itself: the question as a notification, and why a sharing ended. On a device in English they were German.
    func testTheExtensionSpeaksGermanAndEnglish() throws {
        let place = try XCTUnwrap(Bundle.main.builtInPlugInsURL).appendingPathComponent("QuickDeskBroadcast.appex")
        let broadcast = try XCTUnwrap(Bundle(url: place))
        XCTAssertEqual(broadcast.developmentLocalization, "en")
        XCTAssertEqual(broadcast.infoDictionary?["CFBundleAllowMixedLocalizations"] as? Bool, true)
        func table(_ language: String) throws -> [String: String] {
            let url = try XCTUnwrap(broadcast.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language), language)
            return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        }
        let german = try table("de"), english = try table("en")
        XCTAssertEqual(german["%@ wants to view your screen. Tap here to answer."], "%@ möchte Ihren Bildschirm ansehen. Tippen Sie hier, um zu antworten.")
        XCTAssertEqual(Set(german.keys), Set(english.keys))
        XCTAssertEqual(english.filter { $0.key != $0.value }.count, 0, "the keys are the English texts")
    }

    /// Whoever finds no server came with a link, or took the MatDesk server: neither has an address to check, that sentence is for the field.
    @MainActor
    func testEveryRefusalOfTheServerHasASentence() {
        let words = ["quickdesk_off", "invite_required", "invite_unknown", "organisation_blocked", QuickDeskHost.noDeskServer, "anything"]
        let said = words.map { AppModel.explain($0) } + [AppModel.explain(QuickDeskHost.noDeskServer, invited: true), AppModel.Typed.unanswered.line ?? ""]
        XCTAssertEqual(Set(said).count, words.count + 2, "each its own")
    }

    /// iOS asks for the local network before the first connection to a support's server in the same network; without a reason most people say no, and it cannot connect.
    func testTheQuestionForTheLocalNetworkHasAReason() throws {
        let key = "NSLocalNetworkUsageDescription"
        XCTAssertEqual(Bundle.main.infoDictionary?[key] as? String, "QuickDesk connects to the server of your support in the local network.")
        let german = try XCTUnwrap(Bundle.main.url(forResource: "InfoPlist", withExtension: "strings", subdirectory: nil, localization: "de"))
        let table = try XCTUnwrap(NSDictionary(contentsOf: german) as? [String: String])
        XCTAssertEqual(table[key], "QuickDesk verbindet sich im lokalen Netz mit dem Server Ihres Supports.")
    }

    func testTheDeviceKeepsItsIdAndTheServerOnlySeesTheKey() {
        let id = DeviceIdentity.id
        XCTAssertEqual(DeviceIdentity.id, id, "made once, then read from the keychain")
        let key = PcKey.compute(machineId: id, server: QuickDeskTarget.masterURL)
        XCTAssertEqual(key?.count, PcKey.length)
        XCTAssertFalse(key?.contains(id) ?? true)
    }

    @MainActor
    func testTheScreenStaysOnDuringASessionAndForAWhileWhenWaiting() {
        let long = AppModel.waitsAwake + 1
        XCTAssertTrue(AppModel.staysAwake(active: true, busy: true, waiting: false, frontFor: long), "sharing, asked or allowed: as long as it takes")
        XCTAssertTrue(AppModel.staysAwake(active: true, busy: false, waiting: true, frontFor: 60))
        XCTAssertFalse(AppModel.staysAwake(active: true, busy: false, waiting: true, frontFor: long), "a forgotten QuickDesk does not empty the battery")
        XCTAssertFalse(AppModel.staysAwake(active: true, busy: false, waiting: true, frontFor: -long), "nor does one whose clock was set back meanwhile")
        XCTAssertFalse(AppModel.staysAwake(active: false, busy: true, waiting: true, frontFor: 1), "not in front: iOS does not let it")
    }

    private func design(_ values: [String: Any]) throws -> DeskBrand {
        let all = ["designId": "d", "version": 1, "name": "Muster IT"].merging(values) { $1 }
        return try JSONDecoder().decode(DeskBrand.self, from: JSONSerialization.data(withJSONObject: all))
    }

    func testADesignAccentIsTakenPerMode() throws {
        XCTAssertNil(DeskColors.hex(nil, dark: false))
        XCTAssertNil(DeskColors.hex(try design([:]), dark: true))
        let both = try design(["accent": ["light": "#0F6E84", "dark": "#F5C400"]])
        XCTAssertEqual(DeskColors.hex(both, dark: false), 0x0F6E84)
        XCTAssertEqual(DeskColors.hex(both, dark: true), 0xF5C400)
        let one = try design(["accent": ["light": "#0F6E84"]])
        XCTAssertEqual(DeskColors.hex(one, dark: true), 0x0F6E84, "the other mode's, rather than MatDesk's")
    }

    /// The rule of the server and the desktop (Matgate DeskBrandColours.OnAccent): whichever reads better.
    func testTheTextOnAnAccentCanBeRead() {
        for bright in [0xF5C400, 0xFFFF00, 0xFFFFFF, 0xB57BFF] as [UInt32] { XCTAssertTrue(DeskColors.wantsBlack(on: bright), String(bright, radix: 16)) }
        for dark in [0x9333EA, 0x000080, 0x0F6E84, 0x000000] as [UInt32] { XCTAssertFalse(DeskColors.wantsBlack(on: dark), String(dark, radix: 16)) }
    }

    /// With a very large text iOS made "support.muster-systemhaus.de" of "support.mustersystemhaus.de": the address of somebody else, in the question of all places.
    @MainActor
    func testAnAddressIsNeverHyphenated() throws {
        /// What it looks like with these characters at the ends of the lines, in a sentence too.
        func lines(_ parts: String...) throws -> [Data] {
            let address = parts.joined(separator: "\n")
            return [try picture(Text(verbatim: address)), try picture(Text(verbatim: "– über\n\(address)."))]
        }
        func shown(_ address: String) throws -> [Data] {
            [try picture(Text(address: address)), try picture(Text("– über\n\(Text(address: address))."))]
        }
        XCTAssertEqual(try shown("hilfe.example.com"), try lines("hilfe.example.", "com"), "behind a dot")
        // a part that is longer than a line breaks somewhere, and nobody adds a character
        let long = "mustersystemhausberlin.de", seen = try shown("support." + long)
        let isWhole = try long.indices.dropFirst().contains { try lines("support.", String(long[..<$0]), String(long[$0...])) == seen }
        XCTAssertTrue(isWhole, "every character of it, and no other")
        XCTAssertNotEqual(try picture(Text(verbatim: "support." + long)), seen[0], "iOS hyphenates here")
    }

    /// "… möchte Ihren Bildschirm ansehen – über desk." read like the end of the sentence, with "matcloud.info" on the next line.
    @MainActor
    func testAnAddressInASentenceStaysWholeWhereItFits() throws {
        let address = "hilfe.example.com"
        func sentence(_ address: Text) -> Text { Text("– über \(address). Bedienen") }
        func shown(_ type: DynamicTypeSize) throws -> Data { try picture(AddressSentence(address: address, sentence: sentence), type) }
        XCTAssertEqual(try shown(.accessibility3), try picture(Text(verbatim: "– über\nhilfe.example.com.\nBedienen"), .accessibility3), "it has a line of its own")
        XCTAssertEqual(try shown(.accessibility5), try picture(sentence(Text(address: address)), .accessibility5), "too long for a line: behind a dot")
        XCTAssertNotEqual(try shown(.accessibility3), try picture(sentence(Text(address: address)), .accessibility3), "there it would have broken")
    }

    @MainActor
    private func picture(_ text: some View, _ type: DynamicTypeSize = .accessibility5) throws -> Data {
        let renderer = ImageRenderer(content: text.font(.title3).dynamicTypeSize(type).fixedSize(horizontal: false, vertical: true).frame(width: 400, alignment: .leading))
        return try XCTUnwrap(renderer.cgImage?.dataProvider?.data) as Data
    }

    /// The first view of this kind, below `view` or it itself.
    @MainActor
    private func find<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> Kind? {
        if let view = view as? Kind { return view }
        for inner in view.subviews { if let found = find(kind, in: inner) { return found } }
        return nil
    }

    /// Up to iOS 18 whatever scrolled up stood sharply behind the clock and the battery. The simulator has a newer iOS, which blurs it, so the cover is asked for here.
    @MainActor
    func testNothingStandsBehindTheClock() throws {
        let size = CGSize(width: 390, height: 844)
        /// How bright a black page is behind the status bar and below it, scrolled up; and how high the status bar is for it.
        func brightness(covered: Bool) throws -> (behind: CGFloat, below: CGFloat, bar: CGFloat) {
            let host = UIHostingController(rootView: ScrollView { Color.black.frame(height: 3000) }
                .safeAreaInset(edge: .top, spacing: 0) { StatusBarCover(isNeeded: covered) })
            let window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.overrideUserInterfaceStyle = .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            // on top of what the simulator has: a status bar for sure
            host.additionalSafeAreaInsets.top = 60
            host.view.layoutIfNeeded()
            let scroll = try XCTUnwrap(find(UIScrollView.self, in: host.view)), bar = scroll.adjustedContentInset.top
            scroll.contentOffset.y = 500
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
                // what nobody draws on is neither black nor white
                UIColor.gray.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                host.view.layer.render(in: context.cgContext)
            }
            let pixels = try XCTUnwrap(picture.cgImage), data = try XCTUnwrap(pixels.dataProvider?.data) as Data
            func at(_ y: CGFloat) -> CGFloat {
                let place = Int(y) * pixels.bytesPerRow + pixels.width / 2 * 4
                return CGFloat(data[place..<place + 4].min() ?? 0) / 255
            }
            return (at(bar / 2), at(bar + 100), bar)
        }
        let open = try brightness(covered: false), covered = try brightness(covered: true)
        XCTAssertGreaterThanOrEqual(open.bar, 60)
        XCTAssertEqual(covered.bar, open.bar, "the cover takes no room")
        XCTAssertLessThan(open.behind, 0.1, "so it was")
        XCTAssertGreaterThan(covered.behind, 0.9, "the colour of the page")
        XCTAssertLessThan(covered.below, 0.1, "only the status bar is covered")
    }

    // ---- the fixed question ----

    /// What of the question is on the screen, as heights in points.
    private struct Seen {
        /// Its text as it needs it, and what scrolls.
        var needed: CGFloat, scrolls: CGFloat
        /// The part in sight.
        var visible: CGFloat
        /// The two buttons, and the room below what is in sight.
        var buttons: CGFloat, below: CGFloat
    }

    @MainActor
    private func layout(_ size: CGSize, _ type: DynamicTypeSize, height: UserInterfaceSizeClass, note: String? = nil) throws -> Seen {
        let asked = DeskQuestion(session: "session-1", viewer: "Anna Musterfrau (Support)", server: "Support der Muster IT GmbH", address: "desk.example.com",
                                 invited: true, askedAt: Date())
        let brand = try note.map { try design(["questionNote": $0]) }
        func measured(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view.dynamicTypeSize(type).environment(\.verticalSizeClass, height))
                .sizeThatFits(in: CGSize(width: size.width, height: .greatestFiniteMagnitude)).height
        }
        let host = UIHostingController(rootView: QuestionView(question: asked, brand: brand, server: "desk.example.com", answer: { _ in })
            .dynamicTypeSize(type).environment(\.verticalSizeClass, height))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        let scroll = try XCTUnwrap(find(UIScrollView.self, in: host.view), "the question scrolls")
        let insets = scroll.adjustedContentInset
        XCTAssertEqual(scroll.convert(scroll.bounds, to: nil).maxY, size.height, accuracy: 1, "it reaches below the buttons")
        return Seen(needed: measured(QuestionText(question: asked, brand: brand, server: "desk.example.com")), scrolls: scroll.contentSize.height,
                    visible: scroll.bounds.height - insets.top - insets.bottom, buttons: measured(QuestionButtons { _ in }), below: insets.bottom)
    }

    /// The warning "Only allow this if you know this person …" was cut to "…" on a phone on its side and with a large text size: now nothing is, and both buttons stay in
    /// sight.
    @MainActor
    func testTheQuestionIsNeverCutAndItsButtonsStayInSight() throws {
        let note = "Wir rufen Sie vorher immer an. Bitte lassen Sie niemanden zu, der sich nicht mit Namen vorstellt."
        let pages: [(String, CGSize, DynamicTypeSize, UserInterfaceSizeClass, String?)] = [
            ("on its side", CGSize(width: 852, height: 393), .large, .compact, nil),
            ("on its side, with a note", CGSize(width: 852, height: 393), .large, .compact, note),
            ("on its side, large text", CGSize(width: 667, height: 375), .accessibility3, .compact, nil),
            ("on its side, the largest text", CGSize(width: 667, height: 375), .accessibility5, .compact, nil),
            ("upright, large text", CGSize(width: 393, height: 852), .accessibility3, .regular, nil),
            ("upright, the largest text", CGSize(width: 375, height: 667), .accessibility5, .regular, note),
            ("upright", CGSize(width: 393, height: 852), .large, .regular, nil),
        ]
        for (name, size, type, height, note) in pages {
            let seen = try layout(size, type, height: height, note: note)
            XCTAssertGreaterThanOrEqual(seen.scrolls, seen.needed - 1, "\(name): the whole text is there")
            XCTAssertGreaterThanOrEqual(seen.below, seen.buttons - 1, "\(name): both buttons are below what scrolls, inside the window")
            XCTAssertGreaterThan(seen.visible, 44, "\(name): something of the text is in sight")
            if height == .compact { XCTAssertGreaterThan(seen.visible, seen.buttons, "\(name): the question has more room than its buttons") }
            if type >= .accessibility3 { XCTAssertGreaterThan(seen.scrolls, seen.visible + 1, "\(name): it scrolls") }
        }
        let upright = try layout(CGSize(width: 393, height: 852), .large, height: .regular)
        XCTAssertLessThanOrEqual(upright.scrolls, upright.visible + 1, "where it fits nothing scrolls")
    }

    /// That somebody watches stands behind a name of up to 60 characters: the bar was cut after two lines, and only the name was left.
    @MainActor
    func testTheRedBarGrowsWithTheName() {
        func height(_ name: Int, _ type: DynamicTypeSize) -> CGFloat {
            let viewer = String(repeating: "Anna Berger ", count: 5).prefix(name)
            let bar = SessionBar(viewer: String(viewer)) {}.dynamicTypeSize(type).environment(\.verticalSizeClass, .regular)
            return UIHostingController(rootView: bar).sizeThatFits(in: CGSize(width: 375, height: CGFloat.greatestFiniteMagnitude)).height
        }
        for type in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
            XCTAssertGreaterThan(height(60, type), height(34, type) + 10, "\(type): one line more at least")
        }
        XCTAssertGreaterThanOrEqual(height(4, .large), 44, "a finger needs that much for “End”")
    }

    @MainActor
    private func broadcastButton(_ button: BroadcastButton, width: CGFloat, _ type: DynamicTypeSize, _ check: (BroadcastButtonView, UIWindow) throws -> Void) throws {
        let host = UIHostingController(rootView: button.frame(width: width).dynamicTypeSize(type))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        try check(try XCTUnwrap(find(BroadcastButtonView.self, in: host.view)), window)
    }

    /// The most important button had a fixed height: with a very large text its title was cut.
    @MainActor
    func testShareScreenGrowsWithItsText() throws {
        try broadcastButton(BroadcastButton(), width: 330, .large) { view, _ in XCTAssertEqual(view.bounds.height, BroadcastButtonView.minHeight) }
        for (width, type) in [(330, DynamicTypeSize.accessibility3), (330, .accessibility5), (280, .accessibility5)] as [(CGFloat, DynamicTypeSize)] {
            try broadcastButton(BroadcastButton(), width: width, type) { view, _ in
                let title = try XCTUnwrap(view.button.titleLabel)
                let needed = title.sizeThatFits(CGSize(width: title.bounds.width, height: .greatestFiniteMagnitude))
                XCTAssertGreaterThan(title.font.pointSize, 30, "\(type): the text of the button grows")
                XCTAssertEqual((title.attributedText?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment, .center)
                XCTAssertGreaterThanOrEqual(title.bounds.height, needed.height - 1, "\(type), \(width) wide: the whole title is there")
                XCTAssertGreaterThanOrEqual(view.bounds.height, title.bounds.height)
                XCTAssertTrue(view.bounds.contains(title.convert(title.bounds, to: view)), "\(type), \(width) wide: inside the button")
            }
        }
    }

    /// Everything followed the design, only the largest button stayed MatDesk's purple.
    @MainActor
    func testShareScreenHasTheColourOfTheDesign() throws {
        try broadcastButton(BroadcastButton(), width: 330, .large) { view, _ in
            XCTAssertEqual(view.button.configuration?.baseBackgroundColor, UIColor(DeskColors.fill))
            XCTAssertEqual(view.button.configuration?.baseForegroundColor, .white)
        }
        try broadcastButton(BroadcastButton(fill: 0xF5C400), width: 330, .large) { view, _ in
            XCTAssertEqual(view.button.configuration?.baseBackgroundColor, UIColor(Color(hex: 0xF5C400)))
            XCTAssertEqual(view.button.configuration?.baseForegroundColor, .black, "white cannot be read on it")
        }
    }

    /// 21.12.2026 the button did nothing: the picker's own button sat at an endless place with no size. Now ours takes the tap and presses
    /// the picker's – the system's sheet itself does not open in the simulator (no ReplayKit there), so this checks the way to it.
    @MainActor
    func testShareScreenPressesTheButtonOfTheSystemsPicker() throws {
        try broadcastButton(BroadcastButton(), width: 330, .large) { view, window in
            XCTAssertEqual(view.picker.preferredExtension, BroadcastButtonView.extensionId)
            let inner = try XCTUnwrap(view.pickerButtons.first, "the picker has its button")
            XCTAssertEqual(inner.frame, view.picker.bounds, "over the whole area, not at an endless place")
            XCTAssertEqual(view.bounds.size, CGSize(width: 330, height: 52))
            let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            XCTAssertTrue(window.hitTest(center, with: nil) === view.button, "a tap lands on our button")
            let listened = inner.allTargets.flatMap { inner.actions(forTarget: $0, forControlEvent: inner.allControlEvents) ?? [] }
            XCTAssertFalse(listened.isEmpty, "the picker's button listens to the events ours sends it")
        }
    }
}
