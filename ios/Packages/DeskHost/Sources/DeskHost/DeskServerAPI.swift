import Foundation

/// GET /app/api/desk/info (anonymous): what the server is and can do (Mat.Remote.Contracts DeskInfo).
public struct DeskInfo: Decodable, Equatable, Sendable {
    public var api: Int
    public var kind: String
    public var name: String
    public var version: String
    public var quickDesk: Bool
    public var features: [String]
    public var quickDeskMode: String?

    enum CodingKeys: String, CodingKey { case api, kind, name, version, quickDesk, features, quickDeskMode }

    /// `api` makes it a desk server; what else is missing is empty, as the C# reader takes it. Whoever does not get through here is told that there is no desk server at the
    /// address: a server that says less some day must not end up there.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        api = try container.decode(Int.self, forKey: .api)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
        quickDesk = try container.decodeIfPresent(Bool.self, forKey: .quickDesk) ?? false
        features = try container.decodeIfPresent([String].self, forKey: .features) ?? []
        quickDeskMode = try container.decodeIfPresent(String.self, forKey: .quickDeskMode)
    }
}

/// The answer of POST /api/desk/quick (QuickResponse).
public struct QuickRegistration: Equatable, Sendable, Codable {
    public var deskId: String
    public var attachToken: String
    public var expiresIfIdle: Int
    public var pcId: Bool
    public var keptDays: Int?

    public init(deskId: String, attachToken: String, expiresIfIdle: Int, pcId: Bool = false, keptDays: Int? = nil) {
        self.deskId = deskId
        self.attachToken = attachToken
        self.expiresIfIdle = expiresIfIdle
        self.pcId = pcId
        self.keptDays = keptDays
    }

    enum CodingKeys: String, CodingKey { case deskId, attachToken, expiresIfIdle, pcId, keptDays }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deskId = try container.decode(String.self, forKey: .deskId)
        attachToken = try container.decode(String.self, forKey: .attachToken)
        expiresIfIdle = try container.decodeIfPresent(Int.self, forKey: .expiresIfIdle) ?? 120
        pcId = try container.decodeIfPresent(Bool.self, forKey: .pcId) ?? false
        keptDays = try container.decodeIfPresent(Int.self, forKey: .keptDays)
    }
}

/// Why a registration did not work. `refused`: the server will not have this host (its word: quickdesk_off, invite_required, invite_unknown, …) - no retry.
/// `noDeskServer`: something answers at the address, but it is no desk server (a website, another service) - the address is wrong, asking again does not help.
/// `retry`: not now (its word, or the status). `unreachable`: nothing answers. `notSecure`: something answers, but iOS does not trust its certificate or its encryption -
/// the server of a firm that made its own, one that has run out, or somebody in between.
public enum RegistrationError: Error, Equatable {
    case refused(String)
    case noDeskServer
    case retry(String)
    case unreachable
    case notSecure

    /// What an answer other than 200 means. A desk server gives its reasons a word and never answers 401, 404 or 405 on these ways.
    static func of(status: Int, word: String?) -> RegistrationError {
        switch (status, word) {
        case (401, _), (404, _), (405, _): return .noDeskServer
        case (403, let word?): return .refused(word)
        case (409, _): return .retry(word == "id_in_use" ? "id_in_use" : "conflict")
        // passes by itself: timed out, too early, too many requests
        case (408, nil), (425, nil), (429, nil): return .retry("http_\(status)")
        case (300..<500, nil): return .noDeskServer
        default: return .retry(word ?? "http_\(status)")
        }
    }

    /// What it means that no answer came at all, over HTTP or for the socket.
    static func of(_ failure: Error) -> RegistrationError {
        switch failure {
        case let known as RegistrationError: known
        case let failure as URLError where insecure.contains(failure.code): .notSecure
        default: .unreachable
        }
    }

    private static let insecure: Set<URLError.Code> = [
        .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
        .clientCertificateRequired, .clientCertificateRejected, .appTransportSecurityRequiresSecureConnection,
    ]
}

/// A design of the support (step 16, Mat.Remote.Contracts DeskBrand), cleaned as DeskBrand.Clean does.
public struct DeskBrand: Codable, Equatable, Sendable {
    public struct Accent: Codable, Equatable, Sendable { public var light: String?; public var dark: String? }
    public struct Contact: Codable, Equatable, Sendable { public var phone: String?; public var email: String?; public var web: String? }

    public var designId: String
    public var version: Int
    public var name: String
    public var accent: Accent?
    public var welcome: String?
    public var note: String?
    public var contact: Contact?
    public var questionNote: String?
    public var logo: String?
    public var organisation: String?

    /// Every field held to its rules again; nil when what is left is no design.
    public func cleaned() -> DeskBrand? {
        guard let name = BrandText.clean(name, 60), version >= 1, DeskBrand.isDesignId(designId) else { return nil }
        var brand = DeskBrand(designId: designId, version: version, name: name)
        if let accent, BrandText.colour(accent.light) != nil || BrandText.colour(accent.dark) != nil {
            brand.accent = Accent(light: BrandText.colour(accent.light), dark: BrandText.colour(accent.dark))
        }
        brand.welcome = BrandText.clean(welcome, 200)
        brand.note = BrandText.clean(note, 500, paragraphs: true)
        if let contact {
            let cleaned = Contact(phone: BrandText.phone(contact.phone), email: BrandText.email(contact.email), web: BrandText.web(contact.web))
            if cleaned.phone != nil || cleaned.email != nil || cleaned.web != nil { brand.contact = cleaned }
        }
        brand.questionNote = BrandText.clean(questionNote, 200)
        brand.logo = logo == "/desk/quick/brand/\(designId)/\(version).png" ? logo : nil
        brand.organisation = BrandText.clean(organisation, 60)
        return brand
    }

    init(designId: String, version: Int, name: String) {
        self.designId = designId
        self.version = version
        self.name = name
    }

    static func isDesignId(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

enum BrandText {
    static func clean(_ text: String?, _ maxLength: Int, paragraphs: Bool = false) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var out = ""
        var breaks = 0
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars {
            if scalar == "\n" && paragraphs {
                breaks += 1
                if breaks <= 2 { out.unicodeScalars.append(scalar) }
                continue
            }
            if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format { continue }
            breaks = 0
            out.unicodeScalars.append(scalar)
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.count > maxLength { out = String(out.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return out.isEmpty ? nil : out
    }

    static func colour(_ value: String?) -> String? {
        guard let colour = value?.trimmingCharacters(in: .whitespaces), colour.count == 7, colour.first == "#",
              colour.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
        return colour.uppercased()
    }

    static func phone(_ value: String?) -> String? {
        guard let phone = clean(value, 30), phone.contains(where: { $0.isASCII && $0.isNumber }),
              phone.allSatisfy({ ($0.isASCII && $0.isNumber) || "+()-/. ".contains($0) }) else { return nil }
        return phone
    }

    static func email(_ value: String?) -> String? {
        guard let email = value?.trimmingCharacters(in: .whitespaces), (1...254).contains(email.count),
              !email.contains(where: { $0.isWhitespace || "<>\"'?&,;:/\\".contains($0) }),
              let at = email.firstIndex(of: "@"), at != email.startIndex, email.lastIndex(of: "@") == at,
              let dot = email[at...].firstIndex(of: "."), email.distance(from: at, to: dot) > 1, email.index(after: dot) != email.endIndex
        else { return nil }
        return email
    }

    static func web(_ value: String?) -> String? {
        guard let web = clean(value, 200), let url = URL(string: web), url.scheme == "https", url.host != nil, url.user == nil else { return nil }
        return web
    }
}

/// The ways of the Desk-API v1 a host takes over HTTP: the info, the registration, the design.
public struct DeskServerAPI: Sendable {
    public let server: URL
    let session: URLSession

    public init(server: URL, session: URLSession = .shared) {
        self.server = server
        self.session = session
    }

    public static let infoPath = "/app/api/desk/info"
    public static let quickPath = "/api/desk/quick"
    public static let attachPath = "/api/desk/attach"
    public static let brandPath = "/app/api/desk/quick/brand"

    public func url(_ path: String, query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        components.path = (components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path) + path
        components.queryItems = query.isEmpty ? nil : query
        return components.url!
    }

    /// wss:// (ws:// for http) of the attach socket.
    public var attachURL: URL {
        var components = URLComponents(url: url(DeskServerAPI.attachPath), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme == "http" ? "ws" : "wss"
        return components.url!
    }

    /// Who answers at the address. Throws RegistrationError: `noDeskServer` for a website or another service.
    public func info() async throws -> DeskInfo {
        var request = URLRequest(url: url(DeskServerAPI.infoPath), timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (status, data) = try await answer(request)
        guard status == 200 else { throw RegistrationError.of(status: status, word: nil) }
        guard let info = try? JSONDecoder().decode(DeskInfo.self, from: data) else { throw RegistrationError.noDeskServer }
        return info
    }

    private func answer(_ request: URLRequest) async throws -> (status: Int, data: Data) {
        do {
            let (data, response) = try await session.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch {
            throw RegistrationError.of(error)
        }
    }

    /// POST /api/desk/quick. A 409 (this device's fixed id is connected elsewhere) asks again without the key: a random id for this start (DeskHost.FixedIdBusy).
    public func register(name: String, version: String, device: String, target: QuickDeskTarget, pcKey: String?) async throws -> (QuickRegistration, fixedIdBusy: Bool) {
        do {
            return (try await registerOnce(name: name, version: version, device: device, target: target, pcKey: pcKey), false)
        } catch RegistrationError.retry("id_in_use") where pcKey != nil {
            return (try await registerOnce(name: name, version: version, device: device, target: target, pcKey: nil), true)
        }
    }

    func registerOnce(name: String, version: String, device: String, target: QuickDeskTarget, pcKey: String?) async throws -> QuickRegistration {
        var body: [String: Any] = ["name": name, "os": DeskHostInfo.os, "version": version, "device": device]
        if let link = target.link { body["link"] = link } else if let invite = target.invite { body["invite"] = invite }
        if let pcKey { body["pcKey"] = pcKey }
        var request = URLRequest(url: url(DeskServerAPI.quickPath), timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (status, data) = try await answer(request)
        if status == 200 {
            // a page that answers every address the same way
            guard let registration = try? JSONDecoder().decode(QuickRegistration.self, from: data) else { throw RegistrationError.noDeskServer }
            return registration
        }
        let word = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
        throw RegistrationError.of(status: status, word: word)
    }

    /// The design of a code where the server lists "brand"; nil for none (no code, no designs, 404, a broken answer, a logo that is not a small PNG).
    public func brand(code: String?) async -> (DeskBrand, Data?)? {
        guard let code, let info = try? await info(), info.api >= 1, info.features.contains("brand") else { return nil }
        var request = URLRequest(url: url(DeskServerAPI.brandPath, query: [URLQueryItem(name: "code", value: code)]), timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let brand = (try? JSONDecoder().decode(DeskBrand.self, from: data))?.cleaned() else { return nil }
        guard let logoPath = brand.logo else { return (brand, nil) }
        guard let (logo, logoResponse) = try? await session.data(from: url(logoPath)), (logoResponse as? HTTPURLResponse)?.statusCode == 200 else { return (brand, nil) }
        return DeskServerAPI.isAcceptableLogo(logo) ? (brand, logo) : nil
    }

    /// At most 200 KB, the PNG signature, IHDR first, 1…256 pixels each way - checked BEFORE anything decodes it (QuickDeskBrand.IsAcceptableLogo).
    public static func isAcceptableLogo(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(24))
        guard data.count <= 200 * 1024, data.count >= 33, bytes.count == 24,
              bytes[0..<8].elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
              bytes[8..<12].elementsEqual([0, 0, 0, 13]), bytes[12..<16].elementsEqual(Array("IHDR".utf8)) else { return false }
        let width = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
        let height = bytes[20..<24].reduce(0) { $0 << 8 | Int($1) }
        return (1...256).contains(width) && (1...256).contains(height)
    }
}

/// What this host says about itself.
public enum DeskHostInfo {
    #if os(iOS)
    public static let os = "ios"
    #else
    public static let os = "macos"
    #endif
}
