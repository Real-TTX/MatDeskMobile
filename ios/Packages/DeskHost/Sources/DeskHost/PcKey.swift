import CryptoKit
import Foundation

/// The key of this device for one server (Matgate `Mat.Remote.Contracts/Desk/PcKey.cs`): HMAC-SHA256 with the device's id as the key over
/// "matdesk-pc-v1|" + the server's origin, base64url (43 characters). A server with the feature "pcid" gives the same Desk-ID to the same key (kept 90 days without use).
/// The device's id on iOS is a random UUID made once and kept in the keychain of this device (the app's `DeviceIdentity`): the server never sees it, only the key.
public enum PcKey {
    public static let context = "matdesk-pc-v1|"
    public static let length = 43

    public static func compute(machineId: String?, server: URL) -> String? {
        guard let machine = machineId?.trimmingCharacters(in: .whitespacesAndNewlines), usable(machine) else { return nil }
        let key = SymmetricKey(data: Data(machine.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data((context + origin(server)).utf8), using: key)
        return Base64URL.encode(Data(mac))
    }

    /// scheme://host[:port] in lower case, the port only when it is not the scheme's default ([::1] for an IPv6 address).
    public static func origin(_ server: URL) -> String {
        let scheme = server.scheme?.lowercased() ?? "https"
        var host = server.host?.lowercased() ?? ""
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        let standard = (scheme == "https" && server.port == 443) || (scheme == "http" && server.port == 80) || server.port == nil
        return "\(scheme)://\(host)" + (standard ? "" : ":\(server.port!)")
    }

    static func usable(_ id: String) -> Bool {
        id.count >= 8 && id.contains(where: { $0 != "0" && $0 != "-" })
    }
}
