import Foundation
import LocalAuthentication

/// Asks the person to prove they are the device's owner (Face ID, Touch ID,
/// Optic ID or the device password) before a stored key is used.
enum OwnerCheck {
    /// The owner could not be asked, for a reason other than there being no
    /// passcode.
    struct Unavailable: Error, CustomStringConvertible {
        let reason: String
        var description: String {
            String(localized: "You could not be asked to confirm, so nothing was signed: \(reason)", bundle: #bundle)
        }
    }

    /// Whether the person confirmed. Throws ``Unavailable`` when they can't be
    /// asked.
    static func confirm(_ reason: String) async throws -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            guard isPasscodeNotSet(error) else { throw Unavailable(reason: error?.localizedDescription ?? "?") }
            return true
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    /// Only without a passcode is there nothing to ask. Any other failure,
    /// such as a lockout, is not a yes.
    static func isPasscodeNotSet(_ error: NSError?) -> Bool {
        error?.domain == LAError.errorDomain && error?.code == LAError.passcodeNotSet.rawValue
    }
}
