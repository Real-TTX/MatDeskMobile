import DeskHost
import MatKit
import ReplayKit
import SwiftUI

/// MatDesk's accent (#9333EA as a fill; text and symbols take AccentColor: #7E22CE light, #B57BFF dark).
enum DeskColors {
    static let fill = Color(hex: 0x9333EA)
    static let red = Color(red: 0.84, green: 0.11, blue: 0.11)

    /// A design's accent for this mode, else MatDesk's.
    static func accent(_ brand: DeskBrand?, dark: Bool) -> Color {
        guard let hex = dark ? brand?.accent?.dark ?? brand?.accent?.light : brand?.accent?.light ?? brand?.accent?.dark,
              let value = UInt32(hex.dropFirst(), radix: 16) else { return .accentColor }
        return Color(hex: value)
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let viewer = model.viewer {
                    SessionBar(viewer: viewer) { model.endSession() }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        BrandHead(brand: model.brand, logo: model.logo)
                        switch model.phase {
                        case .needAddress:
                            AddressForm()
                        case .preparing:
                            ProgressView("Connecting to the server …").frame(maxWidth: .infinity)
                        case .ready, .sharing:
                            ShareCard()
                        case .failed(let word):
                            Label(AppModel.explain(word), systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                            Button("Other address") { model.changeServer() }
                        }
                        if let problem = model.problem {
                            Text(problem).font(.footnote).foregroundStyle(.secondary)
                        }
                        if let brand = model.brand {
                            BrandTexts(brand: brand)
                        }
                        ServerLine()
                        AboutBlock()
                    }
                    .padding(20)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .tint(DeskColors.accent(model.brand, dark: scheme == .dark))
        }
        .fullScreenCover(item: $model.question) { asked in
            QuestionView(question: asked, brand: model.brand, server: model.target?.server.host ?? "") { allow in model.answer(allow) }
        }
    }
}

/// The red bar while somebody watches (fixed: no design changes it).
struct SessionBar: View {
    let viewer: String
    let end: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.fill")
            Text("\(viewer) is viewing your screen")
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Spacer()
            Button("End", action: end)
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(DeskColors.red)
                .accessibilityHint(Text("Ends the session. Your support no longer sees your screen."))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .foregroundStyle(.white)
        .background(DeskColors.red)
        .accessibilityElement(children: .combine)
    }
}

struct BrandHead: View {
    let brand: DeskBrand?
    let logo: UIImage?

    var body: some View {
        HStack(spacing: 14) {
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

struct AddressForm: View {
    @EnvironmentObject private var model: AppModel
    @State private var address = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open the link your support sent you – or enter the address of your support.")
                .foregroundStyle(.secondary)
            TextField("Address of your support", text: $address)
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
            if invalid {
                Text("That is not a valid address. Example: support.firma.de").font(.footnote).foregroundStyle(.red)
            }
            HStack {
                Button("Connect", action: go).buttonStyle(.borderedProminent)
                Button("Use the MatDesk server") { model.useMaster() }.buttonStyle(.bordered)
            }
        }
    }

    private func go() { invalid = !model.use(typed: address) }
}

/// ID, password and the button that shares the screen.
struct ShareCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let asked = model.target, asked.code != nil {
                Text("Your support already sees you in their list – you don't need to read anything out, they'll get in touch.")
                    .font(.callout)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("YOUR ID").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim: model.deskId.map(DeskIdFormat.format) ?? "– – –")
                    .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                    .textSelection(.enabled)
                    .accessibilityLabel(Text("ID \(model.deskId ?? "")"))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("PASSWORD").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack {
                    Text(verbatim: model.password)
                        .font(.system(size: 28, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    if !model.isSharing {
                        Button { model.newPassword() } label: { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel(Text("New password"))
                    }
                }
            }
            Divider()
            if model.isSharing {
                Label(statusLine, systemImage: model.viewer == nil ? "dot.radiowaves.left.and.right" : "eye.fill")
                    .font(.headline)
                Text("Your support can only view your screen – nobody can operate this device. Before anyone sees it, you are always asked here.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("While QuickDesk is in front, this device does not lock by itself. In other apps it can – iOS then ends the sharing. For the time being, set “Auto-Lock” to “Never” in Settings › Display & Brightness.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(role: .destructive) { model.stopSharing() } label: {
                    Label("Stop sharing", systemImage: "stop.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            } else if let allowed = model.allowedViewer {
                // allowed in the app: now the screen (the broadcast's host accepts the supporter's next connection without asking again)
                Label("You allowed \(allowed) to view your screen.", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                Text("Now tap “Share screen” and then “Start Broadcast”. Your support then sees your screen.")
                    .font(.callout)
                BroadcastButton()
                    .frame(height: 52)
                Button("Do not share") { model.endSession() }
                    .font(.footnote)
            } else {
                Label(statusLine, systemImage: model.isOnline ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                    .font(.headline)
                    .foregroundStyle(model.isOnline ? Color.primary : Color.secondary)
                if model.isOnline {
                    Text("Keep QuickDesk open. Before your support sees anything, QuickDesk asks you here – then you share your screen.")
                        .font(.callout)
                } else if model.wasAway {
                    Text("QuickDesk has to stay open until you share your screen.")
                        .font(.callout).foregroundStyle(.red)
                }
                BroadcastButton()
                    .frame(height: 52)
                Text("You can also share right away: then your support sees the screen as soon as you allow it. While sharing, iOS shows a red symbol at the top. Notifications can show up on the picture – QuickDesk asks before anyone watches.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var statusLine: String {
        if let viewer = model.viewer { return String(localized: "\(viewer) is viewing your screen") }
        switch model.isSharing ? model.status?.phase : model.appStatus?.phase {
        case .online: return String(localized: "Ready. Tell your support your ID and password.")
        case .reconnecting: return String(localized: "The connection broke – QuickDesk reconnects.")
        default: return String(localized: "Connecting to the server …")
        }
    }
}

/// "Bildschirm freigeben": the system's broadcast picker, preselected to QuickDesk's extension, behind a button of our own look.
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> BroadcastButtonView { BroadcastButtonView() }
    func updateUIView(_ uiView: BroadcastButtonView, context: Context) {}
}

/// Our button takes the tap and presses the picker's own button: the picker made its button once, for the size it had then, and does not
/// lay it out again – made with no size, that button sat at an endless place with no size and a tap on the picker reached nothing
/// (21.12.2026). The picker stays below ours, its button over the whole area: iPadOS shows the system's sheet beside that button.
final class BroadcastButtonView: UIView {
    static let extensionId = "info.schmoldt.quickdesk.broadcast"
    let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 52, height: 52))
    let button: UIButton

    init() {
        button = UIButton(configuration: {
            var configuration = UIButton.Configuration.filled()
            configuration.title = String(localized: "Share screen")
            configuration.image = UIImage(systemName: "rectangle.on.rectangle")
            configuration.imagePadding = 8
            configuration.cornerStyle = .large
            configuration.baseBackgroundColor = UIColor(red: 0x93 / 255, green: 0x33 / 255, blue: 0xEA / 255, alpha: 1)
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

/// The fixed question - always the same sentence, default "Ablehnen"; a design only adds its note below it.
struct QuestionView: View {
    let question: DeskQuestion
    let brand: DeskBrand?
    let server: String
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Image(systemName: "eye.trianglebadge.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(DeskColors.red)
                .accessibilityHidden(true)
            Text("Allow someone to view your screen?")
                .font(.title.weight(.bold))
            Text("\(question.viewer) wants to view your screen – via \(server). They cannot operate this device. Only allow this if you know this person and they asked you to. You can end the session at any time with “End” in the red bar.")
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
            Spacer()
            Button { answer(false) } label: {
                Text("Decline").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            Button { answer(true) } label: {
                Text("Allow").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
        .interactiveDismissDisabled()
    }
}

struct BrandTexts: View {
    let brand: DeskBrand

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let welcome = brand.welcome { Text(verbatim: welcome).font(.callout) }
            if let note = brand.note { Text(verbatim: note).font(.footnote).foregroundStyle(.secondary) }
            if let contact = brand.contact {
                HStack {
                    if let phone = contact.phone, let url = URL(string: "tel:" + phone.filter { !$0.isWhitespace }) {
                        Link(destination: url) { Label("Call", systemImage: "phone.fill") }.buttonStyle(.bordered)
                    }
                    if let email = contact.email, let url = URL(string: "mailto:" + email) {
                        Link(destination: url) { Label("E-mail", systemImage: "envelope.fill") }.buttonStyle(.bordered)
                    }
                    if let web = contact.web, let url = URL(string: web) {
                        Link(destination: url) { Label("Website", systemImage: "safari.fill") }.buttonStyle(.bordered)
                    }
                }
            }
        }
    }
}

/// The server's address large, the name it gives itself small (against a "false support"), and the fixed line no design takes away.
struct ServerLine: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if let target = model.target {
            VStack(alignment: .leading, spacing: 4) {
                Text("YOUR SUPPORT").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim: target.server.host ?? target.server.absoluteString).font(.title3.weight(.semibold))
                if let name = model.serverName ?? target.name {
                    Text("calls itself “\(name)”").font(.footnote).foregroundStyle(.secondary)
                }
                if !model.isSharing {
                    Button("Other address") { model.changeServer() }.font(.footnote)
                }
            }
        }
    }
}

struct AboutBlock: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Provided with MatDesk").font(.footnote.weight(.semibold))
            Text(verbatim: "QuickDesk iOS \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                .font(.footnote).foregroundStyle(.secondary)
            Text("for iPhone and iPad").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.top, 8)
    }
}

enum DeskIdFormat {
    /// "123456789" → "123 456 789".
    static func format(_ id: String) -> String {
        guard id.count == 9 else { return id }
        let digits = Array(id)
        return "\(String(digits[0..<3])) \(String(digits[3..<6])) \(String(digits[6..<9]))"
    }
}

extension DeskQuestion: @retroactive Identifiable {
    public var id: String { session }
}
