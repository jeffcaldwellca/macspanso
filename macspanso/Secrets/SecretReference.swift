// macspanso/Secrets/SecretReference.swift
import Foundation

/// The YAML shape of a secret match: the value lives in the Keychain and the
/// file holds only a shell var that runs the helper with the secret's id.
public enum SecretReference {
    public static let varName = "macspanso_secret"
    public static let placeholder = "{{macspanso_secret}}"
    public static let helperPathExpression =
        "$HOME/Library/Application Support/macspanso/bin/macspanso-secret"
    /// If the helper is missing (`sh` exits 127) espanso would type its error text into the
    /// field; this makes a missing helper expand to nothing instead.
    static let commandSuffix = " 2>/dev/null || true"

    public static func command(for id: UUID) -> String {
        "\"\(helperPathExpression)\" get \(id.uuidString)\(commandSuffix)"
    }

    /// The Keychain id if `match` has exactly the secret shape, else nil.
    /// The `cmd` must be byte-for-byte what `command(for:)` writes (suffix included), so a
    /// hand-edited command can never be displayed as a secret.
    public static func secretID(of match: EspansoMatch) -> UUID? {
        guard match.replace == placeholder, match.form == nil,
              let vars = match.vars, vars.count == 1,
              let v = vars.first, v.name == varName, v.type == .shell,
              case .string(let cmd)? = v.params?["cmd"]
        else { return nil }
        let prefix = "\"\(helperPathExpression)\" get "
        guard cmd.hasPrefix(prefix), cmd.hasSuffix(commandSuffix),
              cmd.count > prefix.count + commandSuffix.count,
              let id = UUID(uuidString: String(cmd.dropFirst(prefix.count).dropLast(commandSuffix.count))),
              command(for: id) == cmd
        else { return nil }
        return id
    }

    public static func makeSecret(_ match: EspansoMatch, id: UUID) -> EspansoMatch {
        var m = match
        m.replace = placeholder
        m.form = nil
        m.formFields = nil
        m.vars = [EspansoVar(name: varName, type: .shell, params: [
            "cmd": .string(command(for: id)),
            "shell": .string("sh"),
            "trim": .bool(false),
        ])]
        m.extras["force_mode"] = .string("keys")
        // force_clipboard would push the secret through the pasteboard; propagate_case would
        // let Caps Lock uppercase a password.
        m.extras.removeValue(forKey: "force_clipboard")
        m.propagateCase = nil
        return m
    }

    public static func makePlain(_ match: EspansoMatch, value: String) -> EspansoMatch {
        var m = match
        m.replace = value
        m.vars = nil
        m.extras.removeValue(forKey: "force_mode")
        return m
    }
}

extension EspansoMatch {
    /// The Keychain id when this match is a secret match.
    public var secretID: UUID? { SecretReference.secretID(of: self) }
    public var isSecret: Bool { secretID != nil }
}
