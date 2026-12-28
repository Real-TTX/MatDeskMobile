import DeskHost
import MatKit
import ReplayKit
import SwiftUI

/// MatDesk's accent (#9333EA as a fill; text and symbols take AccentColor: #7E22CE light, #B57BFF dark).
enum DeskColors {
    static let matDesk: UInt32 = 0x9333EA
    static let fill = Color(hex: matDesk)
    static let red = Color(red: 0.84, green: 0.11, blue: 0.11)

    /// The accent a design has for this mode (0xRRGGBB); nil without one.
    static func hex(_ brand: DeskBrand?, dark: Bool) -> UInt32? {
        let chosen = dark ? brand?.accent?.dark ?? brand?.accent?.light : brand?.accent?.light ?? brand?.accent?.dark
        return chosen.flatMap { UInt32($0.dropFirst(), radix: 16) }
    }

    /// A design's accent for this mode, else MatDesk's.
    static func accent(_ brand: DeskBrand?, dark: Bool) -> Color { hex(brand, dark: dark).map { Color(hex: $0) } ?? .accentColor }

    /// Whether text on this fill has to be black: the accent of a design can be a bright one (Matgate DeskBrandColours.OnAccent).
    static func wantsBlack(on fill: UInt32) -> Bool {
        func light(_ shift: UInt32) -> Double {
            let part = Double(fill >> shift & 0xFF) / 255
            return part <= 0.03928 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * light(16) + 0.7152 * light(8) + 0.0722 * light(0)
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05)
    }
}

/// A finger needs 44 points, whatever the size of the text.
private extension View {
    /// The label of a button that is only text or a symbol.
    func tapArea() -> some View { frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
    /// The label of a bordered button: its style adds the rest.
    func tapAreaInBorder() -> some View { frame(minHeight: 30) }
}

/// VoiceOver says it by itself: whoever does not see the page learns of nothing that changes elsewhere on it. `important`: it is heard to the end, whatever comes next.
@MainActor private func announce(_ text: String, important: Bool = false) {
    var line = AttributedString(text)
    line.accessibilitySpeechAnnouncementPriority = important ? .high : .default
    AccessibilityNotification.Announcement(line).post()
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    /// When the newest text came that VoiceOver has heard of.
    @State private var lastText = Date.distantPast

    var body: some View {
        ScrollViewReader { reader in
            // as far as it takes: the field stays where it is, if it can
            page { withAnimation { reader.scrollTo(SendTextForm.buttonRow) } }.onChange(of: model.problem) {
                guard let problem = model.problem else { return }
                announce(problem, important: true)
                withAnimation { reader.scrollTo(RootView.top, anchor: .top) }
            }
            .onChange(of: model.texts.first?.id) { _, new in
                // a new one, not the one below the newest that was put away
                guard let text = model.texts.first(where: { $0.id == new }), text.at > lastText else { return }
                lastText = text.at
                announce(String(localized: "\(ViewerName.shown(text.viewer)) has sent you a text."), important: true)
                // not away from under the fingers of somebody who is writing
                if model.draft.isEmpty { withAnimation { reader.scrollTo(RootView.top, anchor: .top) } }
            }
        }
        .onChange(of: model.refusal) { if let refusal = model.refusal { announce(refusal, important: true) } }
        .tint(DeskColors.accent(model.brand, dark: scheme == .dark))
        .fullScreenCover(item: $model.question) { asked in
            // the address the host that asks is connected to, not the one the app has by now
            QuestionView(question: asked, brand: model.brand, server: asked.address ?? model.target?.server.host ?? "") { allow in model.answer(allow, to: asked) }
        }
    }

    private static let top = "top"

    private func page(showSend: @escaping () -> Void) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BrandHead(brand: model.brand, logo: model.logo).id(RootView.top)
                // why a link did not count, or who is gone: at the top, below the card nobody saw it
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout)
                }
                ForEach(model.texts) { ReceivedText(text: $0) }
                switch model.phase {
                case .needAddress:
                    AddressForm()
                case .preparing:
                    ProgressView("Connecting to the server …").frame(maxWidth: .infinity)
                case .ready, .sharing:
                    ShareCard()
                    if model.takesText, let viewer = model.viewer { SendTextForm(viewer: viewer, showButtons: showSend) }
                case .failed:
                    if let refusal = model.refusal { Label(refusal, systemImage: "exclamationmark.triangle.fill").foregroundStyle(MatTheme.errorText) }
                    switch model.failedStep {
                    case .stopSharing: StopSharingButton()
                    case .tryAgain: Button { model.retry() } label: { Text("Try again").tapAreaInBorder() }.buttonStyle(.bordered)
                    }
                }
                if let brand = model.brand {
                    BrandTexts(brand: brand)
                }
                ServerLine()
                AboutBlock()
            }
            .padding(20)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // the field for a text to the supporter has no key that ends it: Return begins a new line there
        .scrollDismissesKeyboard(.interactively)
        // at the edge of the screen, whatever scrolls below it
        .safeAreaInset(edge: .top, spacing: 0) {
            if let viewer = model.viewer { SessionBar(viewer: viewer) { model.endSession() } } else { StatusBarCover() }
        }
    }
}

/// What scrolls goes behind the status bar, and QuickDesk has no navigation bar to hide it there: up to iOS 18 the text stood sharply behind the clock and the battery.
/// Since iOS 26 the system blurs it, which is not enough for a button: "Bildschirm freigeben" stood in the clock.
struct StatusBarCover: View {
    var body: some View {
        // in the colour of the page: while nothing scrolls there is nothing to see of it
        Color.clear.frame(height: 0).background(Color(.systemBackground), ignoresSafeAreaEdges: [.top, .horizontal])
    }
}

/// The red bar while somebody watches (fixed: no design changes it).
struct SessionBar: View {
    let viewer: String
    let end: () -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        // upright and with a very large text the button has a row of its own: beside it every word would break
        let isTall = type.isAccessibilitySize && height != .compact
        let layout = isTall ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            HStack(spacing: 10) {
                Image(systemName: "eye.fill")
                // the name can be long, and that somebody watches stands behind it: the bar grows, nothing is cut
                Text("\(ViewerName.shown(viewer)) is viewing your screen")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: end) { Text("End").tapAreaInBorder() }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(DeskColors.red)
                .accessibilityHint(Text("Ends the session. Your support no longer sees your screen."))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .foregroundStyle(.white)
        .background(DeskColors.red, ignoresSafeAreaEdges: [.top, .horizontal])
        .accessibilityElement(children: .combine)
    }
}

struct BrandHead: View {
    let brand: DeskBrand?
    let logo: UIImage?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // with a very large text the name needs the whole width: beside the logo it broke in the middle of the word
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
        layout {
            Group {
                if let logo { Image(uiImage: logo).resizable() } else { Image("Logo").resizable() }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 12.5, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: brand?.name ?? "QuickDesk").font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
                if let organisation = brand?.organisation, organisation != brand?.name {
                    Text(verbatim: organisation).font(.subheadline).foregroundStyle(.secondary)
                } else if brand == nil {
                    Text("Remote support for this device").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Without a link: the MatDesk server, which is nearly always the right one, and below it the field for everybody else.
struct AddressForm: View {
    @EnvironmentObject private var model: AppModel
    @State private var text = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Open the link of your support, or paste it below. Without a link, use the MatDesk server.")
                .foregroundStyle(.secondary)
            Button { model.useMaster() } label: {
                Text("Use the MatDesk server").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(DeskColors.fill)
            VStack(alignment: .leading, spacing: 10) {
                TextField("Link or address of your support", text: $text)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                    .focused($isTyping)
                    .onSubmit(connect)
                    .onChange(of: text) { model.typesOn() }
                    .accessibilityIdentifier("address")
                    // the field is as high as its line of text: a finger that lands just beside it counts too. Behind the field, so taps on the text stay the field's own
                    .frame(minHeight: 44)
                    .background { Color.clear.contentShape(Rectangle()).onTapGesture { isTyping = true }.accessibilityHidden(true) }
                if let line = model.typed.line {
                    let isChecking = model.typed == .checking
                    HStack(spacing: 8) {
                        if isChecking { ProgressView() }
                        Text(verbatim: line)
                    }
                    .font(.footnote)
                    .foregroundStyle(isChecking ? Color.secondary : MatTheme.errorText)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { buttons }
                    VStack(alignment: .leading, spacing: 10) { buttons }
                }
            }
        }
        .onChange(of: model.typed) { if let line = model.typed.line { announce(line) } }
    }

    @ViewBuilder private var buttons: some View {
        Button(action: connect) { Text("Connect").tapAreaInBorder() }
            .buttonStyle(.bordered)
            .disabled(isEmpty || model.typed == .checking)
        if model.previous != nil {
            Button { model.returnToPrevious() } label: { Text("Cancel").tapAreaInBorder() }
                .buttonStyle(.bordered)
        }
    }

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func connect() {
        guard !isEmpty else { return }
        // the keyboard goes when something happens; after a typo the person goes on typing
        isTyping = !model.use(typed: text)
    }
}

/// ID, password and the button that shares the screen. Without an ID (the server has not answered yet) only what is wrong: a password alone helps nobody, and a screen that
/// is shared then reaches no one.
struct ShareCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .largeTitle) private var idSize = 40.0
    @ScaledMetric(relativeTo: .title) private var passwordSize = 28.0

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if model.isWaitingInList {
                Text("Your support already sees you in their list. You don’t need to read anything out.")
                    .font(.callout)
            }
            if let id = model.deskId {
                access(id)
                Divider()
            }
            if model.isSharing {
                Label(statusLine, systemImage: model.viewer == nil ? "dot.radiowaves.left.and.right" : "eye.fill")
                    .font(.headline)
                Group {
                    if model.viewer != nil {
                        // the page the support is called for is another app: there iOS leaves the person only its red symbol
                        Text("Now open the app you need help with. To stop sharing from there, tap the red symbol at the top.")
                    } else if let expected = model.expected {
                        // the connection broke, or the broadcast is just beginning: they come without another question, so the card does not promise one
                        if let name = ViewerName.known(expected) {
                            Text("Nobody sees your screen right now. \(name) will see it as soon as the connection is there.")
                        } else {
                            Text("Nobody sees your screen right now. Your support will see it as soon as the connection is there.")
                        }
                    } else {
                        Text("Nobody sees your screen right now. QuickDesk asks you before anyone does.")
                    }
                }
                .font(.callout)
                if model.warnsOfMissedQuestions { NotificationsOff() }
                Text("If the screen locks, sharing ends. For the time being, set “Auto-Lock” to “Never” (Settings › Display & Brightness).")
                    .font(.footnote).foregroundStyle(.secondary)
                StopSharingButton()
            } else if let allowed = model.allowedViewer {
                // allowed in the app: now the screen (the session goes on with the broadcast's host, without a second question)
                Group {
                    if let name = ViewerName.known(allowed) {
                        Label("You allowed \(name) to view your screen.", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("You allowed your support to view your screen.", systemImage: "checkmark.circle.fill")
                    }
                }
                .font(.headline)
                if !model.isOnline { Label(model.statusLine, systemImage: "antenna.radiowaves.left.and.right").font(.callout) }
                Text(verbatim: nextStep)
                    .font(.callout)
                share
                Button { model.endSession() } label: { Text("Do not share").font(.callout).tapArea() }
            } else {
                Label(statusLine, systemImage: model.isOnline ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                    .font(.headline)
                    .foregroundStyle(model.isConnecting ? Color.secondary : Color.primary)
                if model.isOnline {
                    Text("Keep QuickDesk open. Before your support sees anything, QuickDesk asks you here – then you share your screen.")
                        .font(.callout)
                } else if model.wasAway {
                    Text("QuickDesk has to stay open until you share your screen.")
                        .font(.callout).foregroundStyle(MatTheme.errorText)
                }
                if model.warnsOfMissedQuestions { NotificationsOff() }
                if model.deskId != nil {
                    share
                    Text("While sharing, iOS shows a red symbol at the top. Tap it to stop. Notifications that arrive are visible in the picture.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: statusLine) { announce(statusLine, important: model.viewer != nil) }
        // the question has just gone, and VoiceOver begins to read the page from its top
        .onChange(of: model.allowedViewer) { if model.allowedViewer != nil { announce(nextStep, important: true) } }
    }

    private var nextStep: String { String(localized: "Now tap “Share screen” and then “Start Broadcast”. Your support then sees your screen.") }

    /// What the person reads out on the phone. VoiceOver says it character by character: the ID was a number of millions, the password one word.
    private func access(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("YOUR ID").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(verbatim: DeskIdFormat.format(id))
                    .font(.system(size: idSize, weight: .bold, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .textSelection(.enabled)
                    .speechSpellsOutCharacters()
                    .accessibilityLabel(Text("Your ID"))
                    .accessibilityValue(Text(verbatim: DeskIdFormat.spelled(id)))
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("PASSWORD").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                HStack(spacing: 8) {
                    Text(verbatim: model.password)
                        .font(.system(size: passwordSize, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.4)
                        .textSelection(.enabled)
                        .speechSpellsOutCharacters()
                        .accessibilityLabel(Text("Password"))
                        .accessibilityValue(Text(verbatim: DeskIdFormat.spelled(model.password)))
                    if model.offersNewPassword {
                        Button {
                            model.newPassword()
                            announce(String(localized: "Password") + ": " + DeskIdFormat.spelled(model.password))
                        } label: {
                            Image(systemName: "arrow.clockwise").tapArea()
                        }
                        .accessibilityLabel(Text("New password"))
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }

    private var share: some View { BroadcastButton(fill: DeskColors.hex(model.brand, dark: scheme == .dark) ?? DeskColors.matDesk) }

    private var statusLine: String {
        if let viewer = model.viewer { return String(localized: "\(ViewerName.shown(viewer)) is viewing your screen") }
        return model.statusLine
    }
}

/// A text of the supporter. It is only shown: into the clipboard it comes with a tap on "Copy".
struct ReceivedText: View {
    let text: SessionText
    @EnvironmentObject private var model: AppModel
    @State private var isCopied = false
    @State private var showsAll = false

    /// So much of a long one is shown at first: "Copy" stays in sight.
    static let firstLines = 10

    static func isLong(_ text: String) -> Bool { text.count > 600 || text.split(separator: "\n", omittingEmptySubsequences: false).count > firstLines }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let name = ViewerName.known(text.viewer) { Text("Text from \(name)") } else { Text("Text from your support") }
            }
            .font(.headline)
            // never hyphenated, and nothing invisible in it: it may be an address or a key, and a person can select a part of it
            Text(address: text.text, breaks: false)
                .textSelection(.enabled)
                .lineLimit(Self.isLong(text.text) && !showsAll ? Self.firstLines : nil)
                .accessibilityIdentifier("received-text")
            if Self.isLong(text.text), !showsAll {
                Button { showsAll = true } label: { Text("Show all").font(.callout).tapArea() }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder private var buttons: some View {
        Button {
            model.copy(text)
            isCopied = true
            announce(String(localized: "Copied"))
        } label: {
            Label(isCopied ? "Copied" : "Copy", systemImage: isCopied ? "checkmark" : "doc.on.doc").tapAreaInBorder()
        }
        .buttonStyle(.bordered)
        .task(id: isCopied) {
            guard isCopied else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            isCopied = false
        }
        Button { withAnimation { model.putAway(text) } } label: { Text("Delete").tapAreaInBorder() }
            .buttonStyle(.bordered)
            .tint(.secondary)
    }
}

/// A text to the supporter: typed, or pasted with the system's own button - QuickDesk reads the clipboard in no other way.
struct SendTextForm: View {
    let viewer: String
    /// Scrolls the page to `buttonRow`.
    let showButtons: () -> Void
    @EnvironmentObject private var model: AppModel
    @Environment(\.verticalSizeClass) private var height
    @FocusState private var isTyping: Bool

    static let buttonRow = "sendButtons"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if let name = ViewerName.known(viewer) { Text("Send \(name) a text") } else { Text("Send your support a text") }
            }
            .font(.headline)
            TextField("An address or an error message", text: $model.draft, axis: .vertical)
                .lineLimit(1...8)
                .textFieldStyle(.roundedBorder)
                .focused($isTyping)
                .accessibilityIdentifier("draft")
                // as the address: a finger that lands just beside the field counts too
                .frame(minHeight: 44)
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { isTyping = true }.accessibilityHidden(true) }
            if let line = model.sendLine {
                HStack(spacing: 8) {
                    if model.sending?.state == .underWay { ProgressView() }
                    Text(verbatim: line.text)
                }
                .font(.footnote)
                .foregroundStyle(line.isProblem ? MatTheme.errorText : Color.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
            .id(SendTextForm.buttonRow)
        }
        .onChange(of: model.sendLine?.text) { if let line = model.sendLine { announce(line.text) } }
        // iOS only keeps the line one types in above the keyboard, and Return is a new line there: "Send" lay behind the keyboard. A phone on its side has no room for both.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in if isTyping, height != .compact { showButtons() } }
    }

    @ViewBuilder private var buttons: some View {
        SystemPasteButton { model.paste($0) }.fixedSize()
        Button {
            isTyping = false
            model.sendText()
        } label: {
            Text("Send").tapAreaInBorder()
        }
        .buttonStyle(.bordered)
        .disabled(!model.canSend)
    }
}

/// "Einsetzen", the system's own button: a tap on it is the permission to read the clipboard, so iOS asks nothing. SwiftUI's `PasteButton` stays 34 points high whatever it is told.
struct SystemPasteButton: UIViewRepresentable {
    let paste: @MainActor (String) -> Void

    func makeUIView(context: Context) -> SystemPasteView { SystemPasteView() }
    func updateUIView(_ uiView: SystemPasteView, context: Context) { uiView.onPaste = paste }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SystemPasteView, context: Context) -> CGSize? { uiView.size }
}

final class SystemPasteView: UIView {
    var onPaste: (@MainActor (String) -> Void)?
    let control: UIPasteControl

    init() {
        let configuration = UIPasteControl.Configuration()
        configuration.displayMode = .iconAndLabel
        configuration.cornerStyle = .capsule
        configuration.baseBackgroundColor = UIColor(DeskColors.fill)
        configuration.baseForegroundColor = .white
        control = UIPasteControl(configuration: configuration)
        super.init(frame: .zero)
        let accepted = UIPasteConfiguration(forAccepting: NSString.self)
        accepted.addTypeIdentifiers(forAccepting: NSURL.self)
        pasteConfiguration = accepted
        control.target = self
        addSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    var size: CGSize {
        let own = control.intrinsicContentSize
        return CGSize(width: max(44, own.width), height: max(44, own.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        control.frame = bounds
    }

    override func paste(itemProviders: [NSItemProvider]) {
        Task { @MainActor in
            var texts: [String] = []
            for provider in itemProviders { if let text = await Self.text(of: provider) { texts.append(text) } }
            if !texts.isEmpty { onPaste?(texts.joined(separator: "\n")) }
        }
    }

    /// The text of what was copied; of a link that is nothing else, its address.
    private static func text(of provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: String.self) {
            return await withCheckedContinuation { done in _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) } }
        }
        guard provider.canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { done in _ = provider.loadObject(ofClass: URL.self) { url, _ in done.resume(returning: url?.absoluteString) } }
    }
}

struct StopSharingButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Button(role: .destructive) { model.stopSharing() } label: {
            Label("Stop sharing", systemImage: "stop.circle.fill").frame(maxWidth: .infinity).tapAreaInBorder()
        }
        .buttonStyle(.bordered)
        // the role alone makes nothing red here: the page has a colour of its own (also that of a design)
        .tint(MatTheme.errorTint)
    }
}

/// Without notifications a question does not reach the person in another app: after three minutes the server gives up, and the supporter only hears that nobody answered.
struct NotificationsOff: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Notifications are off. Stay in QuickDesk, otherwise you do not see when your support asks.", systemImage: "bell.slash.fill")
            Button {
                if let settings = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(settings) }
            } label: {
                Text("Turn on notifications").tapArea()
            }
        }
        .font(.callout)
    }
}

/// "Bildschirm freigeben": the system's broadcast picker, preselected to QuickDesk's extension, behind a button of our own look.
struct BroadcastButton: UIViewRepresentable {
    /// Its colour (0xRRGGBB): the accent of the design, else MatDesk's.
    var fill = DeskColors.matDesk

    func makeUIView(context: Context) -> BroadcastButtonView { BroadcastButtonView() }
    func updateUIView(_ uiView: BroadcastButtonView, context: Context) { uiView.show(fill, large: context.environment.dynamicTypeSize.isAccessibilitySize) }

    /// As wide as there is room, and as high as its text needs there: with a large text size that is two lines.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BroadcastButtonView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }
}

/// Our button takes the tap and presses the picker's own button: the picker made its button once, for the size it had then, and does not
/// lay it out again – made with no size, that button sat at an endless place with no size and a tap on the picker reached nothing
/// (21.12.2026). The picker stays below ours, its button over the whole area: iPadOS shows the system's sheet beside that button.
final class BroadcastButtonView: UIView {
    static let extensionId = "info.schmoldt.quickdesk.broadcast"
    static let minHeight: CGFloat = 52
    let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
    let button: UIButton

    init() {
        button = UIButton(configuration: {
            var configuration = UIButton.Configuration.filled()
            configuration.title = String(localized: "Share screen")
            configuration.imagePadding = 8
            // it looks like the other large buttons, which SwiftUI draws: those are capsules since iOS 26
            if #available(iOS 26, *) { configuration.cornerStyle = .capsule } else { configuration.cornerStyle = .large }
            configuration.titleAlignment = .center
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                // two lines with a very large text
                let lines = NSMutableParagraphStyle()
                lines.alignment = .center
                var headline = attributes.merging(AttributeContainer([.paragraphStyle: lines]))
                headline.uiKit.font = attributes.uiKit.font.map { UIFont(descriptor: $0.fontDescriptor.withSymbolicTraits(.traitBold) ?? $0.fontDescriptor, size: 0) }
                return headline
            }
            return configuration
        }())
        super.init(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
        picker.preferredExtension = Self.extensionId
        picker.showsMicrophoneButton = false
        picker.accessibilityElementsHidden = true
        for inner in pickerButtons {
            inner.setImage(nil, for: .normal)
            inner.imageView?.alpha = 0
        }
        addSubview(picker)
        addSubview(button)
        button.addAction(UIAction { [weak self] _ in self?.openSystemSheet() }, for: .primaryActionTriggered)
        show(DeskColors.matDesk, large: false)
    }

    /// `large`: a very large text needs the whole width, so the symbol goes.
    func show(_ fill: UInt32, large: Bool) {
        button.configuration?.baseBackgroundColor = UIColor(Color(hex: fill))
        button.configuration?.baseForegroundColor = DeskColors.wantsBlack(on: fill) ? .black : .white
        button.configuration?.image = large ? nil : UIImage(systemName: "rectangle.on.rectangle")
    }

    /// Asked for its size, a button answers for one line of text. Laid out with plenty of room its title takes the lines it needs.
    func height(for width: CGFloat) -> CGFloat {
        button.frame = CGRect(x: 0, y: 0, width: width, height: 2000)
        button.layoutIfNeeded()
        setNeedsLayout()
        guard let title = button.titleLabel, let insets = button.configuration?.contentInsets else { return Self.minHeight }
        return max(Self.minHeight, (title.bounds.height + insets.top + insets.bottom).rounded(.up))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    override func layoutSubviews() {
        super.layoutSubviews()
        picker.frame = bounds
        button.frame = bounds
        for inner in pickerButtons { inner.frame = picker.bounds }
    }

    /// The buttons of the picker (one): what a tap on the picker would press.
    var pickerButtons: [UIButton] { picker.subviews.compactMap { $0 as? UIButton } }

    /// Presses the picker's button with the events it listens to: the system's sheet "Bildschirm übertragen" opens, QuickDesk chosen.
    func openSystemSheet() {
        for inner in pickerButtons {
            inner.sendActions(for: inner.allControlEvents.isEmpty ? .touchUpInside : inner.allControlEvents)
        }
    }
}

/// The fixed question - always the same sentence, default "Ablehnen"; a design only adds its note below it. The sentence is a warning: it is never cut, where it does not
/// fit (landscape, a large text size) it scrolls. The buttons are always in sight below it.
struct QuestionView: View {
    let question: DeskQuestion
    let brand: DeskBrand?
    let server: String
    let answer: (Bool) -> Void

    /// As wide as one can read; a very large text needs all there is.
    static func width(_ type: DynamicTypeSize) -> CGFloat { type.isAccessibilitySize ? .infinity : 560 }

    var body: some View {
        GeometryReader { area in
            ScrollView {
                QuestionText(question: question, brand: brand, server: server)
                    .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { QuestionButtons(answer: answer) }
        .safeAreaInset(edge: .top, spacing: 0) { StatusBarCover() }
        .interactiveDismissDisabled()
    }
}

struct QuestionText: View {
    let question: DeskQuestion
    let brand: DeskBrand?
    let server: String
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // a phone on its side has no room for it
            if height != .compact {
                Image(systemName: "eye.trianglebadge.exclamationmark")
                    .font(.system(size: 44))
                    .foregroundStyle(DeskColors.red)
                    .accessibilityHidden(true)
            }
            Text("Allow someone to view your screen?")
                .font(.title.weight(.bold))
            AddressSentence(address: server) { address in
                Text("\(ViewerName.shown(question.viewer)) wants to view your screen – via \(address). They cannot operate this device. Only allow this if you know this person and they asked you to. You can end the session at any time with “End” in the red bar.")
            }
            .font(.body)
            if !question.server.isEmpty, question.server != server {
                Text("The server calls itself “\(question.server)”.").font(.footnote).foregroundStyle(.secondary)
            }
            if let note = brand?.questionNote {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Note from your support").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(verbatim: note).font(.callout)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(maxWidth: QuestionView.width(type), alignment: .leading)
    }
}

/// "Ablehnen" first and highlighted: the default.
struct QuestionButtons: View {
    let answer: (Bool) -> Void
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Group {
            if height == .compact {
                // a phone on its side: one below the other they left two lines of the question with a very large text
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { buttons }
                    VStack(spacing: 14) { buttons }
                }
            } else {
                VStack(spacing: 14) { buttons }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: QuestionView.width(type))
        .frame(maxWidth: .infinity)
        // the colour of the page, not .bar: on a material iOS fills a bordered button so faintly that "Allow" looked like a word, not like a button
        .background { Color(.systemBackground).overlay(alignment: .top) { Divider() }.ignoresSafeArea(edges: [.bottom, .horizontal]) }
    }

    @ViewBuilder private var buttons: some View {
        Button { answer(false) } label: {
            Text("Decline").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        // the question is fixed: no design changes its colour, and in dark mode the accent for text would be too bright for white
        .tint(DeskColors.fill)
        .keyboardShortcut(.defaultAction)
        Button { answer(true) } label: {
            Text("Allow").frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        // said here because this page stands outside the tint of the root: without one iOS fills it grey, and that is how a button looks that cannot be tapped
        .tint(.accentColor)
    }
}

struct BrandTexts: View {
    let brand: DeskBrand

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let welcome = brand.welcome { Text(verbatim: welcome).font(.callout) }
            if let note = brand.note { Text(verbatim: note).font(.footnote).foregroundStyle(.secondary) }
            if let contact = brand.contact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { links(contact) }
                    VStack(alignment: .leading, spacing: 10) { links(contact) }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    @ViewBuilder private func links(_ contact: DeskBrand.Contact) -> some View {
        if let phone = contact.phone, let url = Self.call(phone) {
            Link(destination: url) { Label("Call", systemImage: "phone.fill").tapAreaInBorder() }
        }
        if let email = contact.email, let url = URL(string: "mailto:" + email) {
            Link(destination: url) { Label("E-mail", systemImage: "envelope.fill").tapAreaInBorder() }
        }
        if let web = contact.web, let url = URL(string: web) {
            Link(destination: url) { Label("Website", systemImage: "safari.fill").tapAreaInBorder() }
        }
    }

    /// The number as people write it, "+49 (0) 40 / 123-456": the phone takes a plus and digits, and behind a country code nobody dials the zero in brackets.
    static func call(_ phone: String) -> URL? {
        let isAbroad = phone.first { !$0.isWhitespace } == "+"
        let digits = (isAbroad ? phone.replacingOccurrences(of: "(0)", with: "") : phone).filter { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : URL(string: "tel:" + (isAbroad ? "+" : "") + digits)
    }
}

/// The server's address large, the name it gives itself small (against a "false support"), and the fixed line no design takes away.
struct ServerLine: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let target = model.target {
            let address = target.server.host ?? target.server.absoluteString
            VStack(alignment: .leading, spacing: 4) {
                // only what QuickDesk knows: anybody can write an address into a link, so it never says "your support"
                Text(model.isOnline ? "CONNECTED TO" : model.isConnecting ? "SERVER" : "NOT CONNECTED TO").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(address: address).font(.title3.weight(.semibold))
                if let name = model.serverName ?? target.name {
                    Text("calls itself “\(name)”").font(.footnote).foregroundStyle(.secondary)
                }
                if model.offersOtherAddress {
                    Button { model.changeServer() } label: { Text("Other address").font(.callout).tapArea() }
                }
            }
        }
    }
}

/// What QuickDesk is, on the page itself: a page of its own would hide the red bar, and the question could not come up over it.
struct AboutBlock: View {
    private static let isGerman = Bundle.main.preferredLocalizations.first?.hasPrefix("de") == true
    static let privacy = URL(string: isGerman ? "https://matthix.de/matdesk-datenschutz" : "https://matthix.de/matdesk-privacy")!
    static let help = URL(string: isGerman ? "https://matthix.de/matdesk" : "https://matthix.de/matdesk-en")!
    static let imprint = URL(string: "https://matthix.de/impressum")!

    /// "0.1.0 (20261222.1830)": every upload has a build of its own, the version stays.
    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Provided with MatDesk").fontWeight(.semibold)
            Text("No advertising, no tracking, no analytics. Only those you allow see your screen. The picture and the texts go through the server QuickDesk is connected to.")
                .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { links }
                VStack(alignment: .leading, spacing: 0) { links }
            }
            Group {
                Text("QuickDesk speaks German and English. The language is changed in the settings of iOS.")
                Text(verbatim: "QuickDesk iOS \(Self.version)").accessibilityIdentifier("version")
                Text(verbatim: "© 2026 Matthias Schmoldt")
            }
            .foregroundStyle(.secondary)
        }
        .font(.footnote)
        .padding(.top, 8)
    }

    @ViewBuilder private var links: some View {
        Link(destination: Self.privacy) { Text("Privacy policy").tapArea() }
        Link(destination: Self.help) { Text("Help and support").tapArea() }
        Link(destination: Self.imprint) { Text("Imprint").tapArea() }
    }
}

/// A sentence with the address of a server in it (`Text(address:)` is MatKit's: never hyphenated). The address stays whole as long as it fits on a line: "… via desk."
/// read like the end of the sentence.
struct AddressSentence: View {
    let address: String
    let sentence: (Text) -> Text

    var body: some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                // nothing to see, only as wide as the address with the mark behind it
                Text(verbatim: address + ".").lineLimit(1).hidden().frame(height: 0)
                sentence(Text(address: address, breaks: false)).frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            sentence(Text(address: address))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sentence(Text(verbatim: address)))
        .accessibilityAddTraits(.isStaticText)
    }
}

enum DeskIdFormat {
    /// "123456789" → "123 456 789".
    static func format(_ id: String) -> String {
        guard id.count == 9 else { return id }
        let digits = Array(id)
        return "\(String(digits[0..<3])) \(String(digits[3..<6])) \(String(digits[6..<9]))"
    }

    /// "Ab3xYz" → "A b 3 x Y z": what VoiceOver reads, one character after the other.
    static func spelled(_ text: String) -> String { text.map(String.init).joined(separator: " ") }
}

extension DeskQuestion: @retroactive Identifiable {
    public var id: String { session }
}
