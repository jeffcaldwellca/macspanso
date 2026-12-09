import Foundation
import LocalAuthentication

/// Proves the user is present (Touch ID with password fallback). Main-actor isolated so
/// `SecretAccess` can call it and fakes can keep plain state without data races.
@MainActor
protocol Authenticator: AnyObject {
    func authenticate(reason: String) async -> Bool
}

/// `LAContext.evaluatePolicy(.deviceOwnerAuthentication)`. Any error (cancel, failure,
/// policy unavailable) is a refusal: fail closed.
final class LAAuthenticator: Authenticator {
    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        let ok = await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
                continuation.resume(returning: ok)
            }
        }
        // Defensive: an LAContext deallocated while its prompt is up invalidates the evaluation,
        // and the optimizer may end a local's lifetime after its last use. Keep it alive until
        // the reply arrives.
        withExtendedLifetime(context) {}
        return ok
    }
}
