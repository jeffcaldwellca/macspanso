import Foundation

/// Failure codes a secret lookup can report over the wire.
enum SecretFailure: String {
    case missing, unknown, denied, retype, error
}

enum SecretWireResponse: Equatable {
    case value(String)
    case failure(SecretFailure)
}

// Never render a value, even by accident (interpolation, `dump`, test failure messages).
extension SecretWireResponse: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        switch self {
        case .value: return "value(<redacted>)"
        case .failure(let f): return "failure(\(f.rawValue))"
        }
    }

    var debugDescription: String { description }

    var customMirror: Mirror {
        switch self {
        case .value: return Mirror(self, children: ["value": "<redacted>"], displayStyle: .enum)
        case .failure(let f): return Mirror(self, children: ["failure": f], displayStyle: .enum)
        }
    }
}

/// Line-based wire format shared by the app and the `macspanso-secret` helper.
/// Request: `GET <UUID>\n`. Response: `OK <base64 UTF-8>\n` or `ERR <code>\n`.
/// Nothing here logs or prints; secret values only ever appear in returned Data.
enum SecretWire {
    static let socketRelativePath = "macspanso/run/secret.sock"

    static func socketURL(appSupport: URL) -> URL {
        appSupport.appendingPathComponent(socketRelativePath)
    }

    static func encodeRequest(_ id: UUID) -> Data {
        Data("GET \(id.uuidString)\n".utf8)
    }

    static func parseRequest(_ line: Data) -> UUID? {
        guard let text = lineText(line), text.hasPrefix("GET ") else { return nil }
        return UUID(uuidString: String(text.dropFirst(4)))
    }

    static func encodeResponse(_ r: SecretWireResponse) -> Data {
        switch r {
        case .value(let s): return Data("OK \(Data(s.utf8).base64EncodedString())\n".utf8)
        case .failure(let f): return Data("ERR \(f.rawValue)\n".utf8)
        }
    }

    static func parseResponse(_ line: Data) -> SecretWireResponse? {
        guard let text = lineText(line) else { return nil }
        if text.hasPrefix("OK ") {
            guard let data = Data(base64Encoded: String(text.dropFirst(3))),
                  let s = String(data: data, encoding: .utf8) else { return nil }
            return .value(s)
        }
        if text.hasPrefix("ERR ") {
            return .failure(SecretFailure(rawValue: String(text.dropFirst(4))) ?? .error)
        }
        return nil
    }

    /// Decodes UTF-8 and strips at most one trailing newline.
    private static func lineText(_ line: Data) -> String? {
        guard var s = String(data: line, encoding: .utf8) else { return nil }
        if s.hasSuffix("\n") { s.removeLast() }
        return s
    }
}
