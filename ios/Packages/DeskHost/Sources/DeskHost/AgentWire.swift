import Foundation

/// One message of the wire between a desk server and a host (Matgate `Mat.Desk.Server/Wire/AgentWire.cs`): one binary WebSocket message
/// `[4 bytes: length of the header, big endian][header: UTF-8 JSON][payload: raw bytes, may be empty]`. The header is `{ id, kind, op, error?, data? }`:
/// a request ("req", answered by exactly one "res" with the same id), an answer, or an event ("evt", no answer).
public struct AgentFrame: Equatable, @unchecked Sendable {
    public var id: Int64
    public var kind: String
    public var op: String
    public var error: String?
    public var data: [String: Any]?
    public var payload: Data

    public init(id: Int64 = 0, kind: String, op: String, error: String? = nil, data: [String: Any]? = nil, payload: Data = Data()) {
        self.id = id
        self.kind = kind
        self.op = op
        self.error = error
        self.data = data
        self.payload = payload
    }

    public static func event(_ op: String, _ data: [String: Any]? = nil, payload: Data = Data()) -> AgentFrame {
        AgentFrame(kind: "evt", op: op, data: data, payload: payload)
    }

    // A field of the wrong type reads as if it were not there (as AgentFrame.Text/Long/Int/Bool in C#).
    public func text(_ name: String) -> String? { data?[name] as? String }

    public func int(_ name: String, _ fallback: Int = 0) -> Int {
        guard let value = data?[name] else { return fallback }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.intValue }
        return fallback
    }

    public func bool(_ name: String, _ fallback: Bool = false) -> Bool {
        guard let number = data?[name] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return fallback }
        return number.boolValue
    }

    public static func == (left: AgentFrame, right: AgentFrame) -> Bool {
        left.id == right.id && left.kind == right.kind && left.op == right.op && left.error == right.error && left.payload == right.payload
            && NSDictionary(dictionary: left.data ?? [:]).isEqual(to: right.data ?? [:])
    }
}

public enum AgentWireError: Error, Equatable {
    case tooShort, badHeaderLength, badHeader, tooLarge
}

public enum AgentWire {
    public static let protocolVersion = "1"

    /// Header + payload (AgentWire.MaxMessageBytes).
    public static let maxMessageBytes = 4 * 1024 * 1024

    public static func encode(_ frame: AgentFrame) -> Data {
        var header: [String: Any] = ["id": frame.id, "kind": frame.kind, "op": frame.op]
        if let error = frame.error { header["error"] = error }
        if let data = frame.data { header["data"] = data }
        let json = (try? JSONSerialization.data(withJSONObject: header, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        var message = Data(capacity: 4 + json.count + frame.payload.count)
        let length = UInt32(json.count).bigEndian
        withUnsafeBytes(of: length) { message.append(contentsOf: $0) }
        message.append(json)
        message.append(frame.payload)
        return message
    }

    public static func decode(_ message: Data) throws -> AgentFrame {
        guard message.count >= 4 else { throw AgentWireError.tooShort }
        if message.count > maxMessageBytes { throw AgentWireError.tooLarge }
        let bytes = [UInt8](message.prefix(4))
        let length = Int(UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3]))
        guard length >= 2, length <= message.count - 4 else { throw AgentWireError.badHeaderLength }
        let start = message.startIndex
        let header = message.subdata(in: (start + 4)..<(start + 4 + length))
        guard let object = try? JSONSerialization.jsonObject(with: header) as? [String: Any] else { throw AgentWireError.badHeader }
        let id = (object["id"] as? NSNumber)?.int64Value ?? 0
        return AgentFrame(
            id: id,
            kind: object["kind"] as? String ?? "",
            op: object["op"] as? String ?? "",
            error: object["error"] as? String,
            data: object["data"] as? [String: Any],
            payload: message.subdata(in: (start + 4 + length)..<message.endIndex))
    }
}
