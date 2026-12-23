import Foundation

/// Every failure NAS Guy can surface, typed so the UI can pick the right
/// presentation (inline form error, banner, or decision alert) and recovery.
///
/// Messages never contain tokens, URLs, raw responses, or stack traces.
enum DSMError: Error, Sendable, Equatable {
    // Authentication
    case invalidCredentials
    case otpRequired
    case invalidOTP
    case otpEnforced
    case disabledAccount
    case permissionDenied(feature: String?)
    case blockedSourceIP
    case passwordExpired
    case passwordChangeRequired
    case sessionExpired

    // Capability
    case packageUnavailable(String)
    case apiUnavailable(String)
    case unsupportedAPIVersion(String)

    // Transport & trust
    case untrustedCertificate(CertificateInfo)
    case certificateChanged(pinnedFingerprint: String, presented: CertificateInfo)
    case hostMismatch(CertificateInfo)
    case insecureTransportNotAllowed
    case quickConnectResolutionFailed(String)
    case nasUnreachable
    case timeout
    case offline
    /// macOS Local Network privacy is blocking access to a LAN address.
    case localNetworkAccessDenied
    case malformedResponse(String)
    case httpStatus(Int)

    // Files & transfers
    case fileConflict(name: String)
    case fileNotFound
    case invalidName
    case insufficientNASStorage
    case insufficientLocalStorage
    case localDestinationUnavailable
    case localFileUnreadable(name: String)
    case unsafeRemotePath

    // General
    case cancelled
    case partialCompletion(succeeded: Int, failed: Int)
    /// A DSM error code without a more specific mapping.
    case server(code: Int, api: String)

    var isCancellation: Bool {
        if case .cancelled = self { return true }
        return false
    }

    /// Errors that mean the NAS could not be reached at all.
    var isConnectivityFailure: Bool {
        switch self {
        case .nasUnreachable, .timeout, .offline, .quickConnectResolutionFailed, .localNetworkAccessDenied: true
        default: false
        }
    }

    var isAuthenticationFailure: Bool {
        switch self {
        case .invalidCredentials, .otpRequired, .invalidOTP, .otpEnforced, .disabledAccount, .blockedSourceIP,
             .passwordExpired, .passwordChangeRequired, .sessionExpired: true
        default: false
        }
    }

    var isTrustFailure: Bool {
        switch self {
        case .untrustedCertificate, .certificateChanged, .hostMismatch: true
        default: false
        }
    }
}

extension DSMError: LocalizedError {
    var errorDescription: String? { presentation.title }
    var failureReason: String? { presentation.message }
    var recoverySuggestion: String? { presentation.recovery }
}

/// User-facing wording for an error.
struct ErrorPresentation: Sendable, Equatable {
    var title: String
    var message: String
    var recovery: String?
}

extension DSMError {
    var presentation: ErrorPresentation {
        switch self {
        case .invalidCredentials:
            ErrorPresentation(title: "Incorrect username or password",
                              message: "DSM didn’t accept these credentials.",
                              recovery: "Check the username and password, then try again. Repeated failures can temporarily block this Mac.")
        case .otpRequired:
            ErrorPresentation(title: "Verification code required",
                              message: "This account uses two-factor authentication.",
                              recovery: "Enter the current code from your authenticator app.")
        case .invalidOTP:
            ErrorPresentation(title: "That code didn’t work",
                              message: "The verification code was incorrect or has expired.",
                              recovery: "Wait for a new code in your authenticator app and enter it.")
        case .otpEnforced:
            ErrorPresentation(title: "Two-factor authentication must be set up",
                              message: "This NAS requires two-factor authentication for your account, but it hasn’t been set up yet.",
                              recovery: "Sign in to DSM in a browser once to set up two-factor authentication, then connect again.")
        case .disabledAccount:
            ErrorPresentation(title: "Account disabled",
                              message: "This DSM account has been disabled.",
                              recovery: "Ask the NAS administrator to enable the account.")
        case .permissionDenied(let feature):
            ErrorPresentation(title: "Permission denied",
                              message: feature.map { "Your DSM account doesn’t have permission to use \($0)." } ?? "Your DSM account doesn’t have permission for this action.",
                              recovery: "An administrator can grant access in DSM.")
        case .blockedSourceIP:
            ErrorPresentation(title: "This Mac has been blocked",
                              message: "The NAS blocked this Mac’s IP address, usually after several failed sign-in attempts.",
                              recovery: "Wait for the block to expire, or ask the administrator to remove it in DSM’s Security settings.")
        case .passwordExpired:
            ErrorPresentation(title: "Password expired",
                              message: "The password for this account has expired and can’t be changed from here.",
                              recovery: "Ask the NAS administrator to reset it.")
        case .passwordChangeRequired:
            ErrorPresentation(title: "Password change required",
                              message: "DSM requires a new password for this account before it can be used.",
                              recovery: "Change the password by signing in to DSM in a browser, then connect again.")
        case .sessionExpired:
            ErrorPresentation(title: "Session expired",
                              message: "Your DSM session ended.",
                              recovery: "Reconnect to continue.")
        case .packageUnavailable(let package):
            ErrorPresentation(title: "\(package) isn’t available",
                              message: "\(package) isn’t installed or running on this NAS.",
                              recovery: "Install or start \(package) in DSM’s Package Center.")
        case .apiUnavailable(let feature):
            ErrorPresentation(title: "Not supported by this NAS",
                              message: "This NAS doesn’t offer \(feature) to NAS Guy.",
                              recovery: nil)
        case .unsupportedAPIVersion(let feature):
            ErrorPresentation(title: "Unsupported DSM version",
                              message: "The version of \(feature) on this NAS isn’t one NAS Guy supports.",
                              recovery: "Updating DSM or the package may help.")
        case .untrustedCertificate(let info):
            ErrorPresentation(title: "Certificate not trusted",
                              message: info.isSelfSigned ? "The NAS presented a self-signed certificate." : "The NAS presented a certificate that macOS doesn’t trust.",
                              recovery: "Review the certificate details. Trust it only if the fingerprint matches the one shown in DSM.")
        case .certificateChanged:
            ErrorPresentation(title: "The certificate has changed",
                              message: "The NAS presented a different certificate from the one you trusted. This can happen after a certificate renewal, but it can also mean someone is intercepting the connection.",
                              recovery: "Compare both fingerprints with DSM before replacing the trusted certificate.")
        case .hostMismatch(let info):
            ErrorPresentation(title: "Certificate name mismatch",
                              message: "The certificate isn’t issued for “\(info.requestedHost)”.",
                              recovery: "Connect using the name on the certificate, or review and trust this specific certificate.")
        case .insecureTransportNotAllowed:
            ErrorPresentation(title: "Secure connection required",
                              message: "NAS Guy won’t switch to unencrypted HTTP on its own.",
                              recovery: "Enable HTTP for this connection under Advanced only if the NAS is on a network you trust.")
        case .quickConnectResolutionFailed(let reason):
            ErrorPresentation(title: "QuickConnect couldn’t reach this NAS",
                              message: reason,
                              recovery: "Check the QuickConnect ID, or connect with the NAS’s DDNS name or direct address instead.")
        case .nasUnreachable:
            ErrorPresentation(title: "Can’t reach the NAS",
                              message: "NAS Guy couldn’t reach the NAS at this address.",
                              recovery: "Check that the NAS is on and that the address and port are correct.")
        case .timeout:
            ErrorPresentation(title: "The NAS didn’t respond in time",
                              message: "The request took too long.",
                              recovery: "Check your network connection and try again.")
        case .offline:
            ErrorPresentation(title: "You’re offline",
                              message: "This Mac isn’t connected to a network.",
                              recovery: "Connect to a network and try again.")
        case .localNetworkAccessDenied:
            ErrorPresentation(title: "Local network access is off for NAS Guy",
                              message: "macOS is blocking NAS Guy from reaching devices on your local network.",
                              recovery: "Turn on NAS Guy in System Settings › Privacy & Security › Local Network, then reconnect.")
        case .malformedResponse:
            ErrorPresentation(title: "Unexpected response",
                              message: "The NAS responded in a way NAS Guy didn’t expect.",
                              recovery: "Try again. If it keeps happening, export diagnostics from Settings.")
        case .httpStatus(let code):
            ErrorPresentation(title: "The NAS returned an error",
                              message: "The web server on the NAS responded with status \(code).",
                              recovery: "Check that the port belongs to DSM and try again.")
        case .fileConflict(let name):
            ErrorPresentation(title: "“\(name)” already exists",
                              message: "An item with this name already exists in the destination.",
                              recovery: "Choose whether to replace it, keep both, or skip it.")
        case .fileNotFound:
            ErrorPresentation(title: "Item not found",
                              message: "The file or folder no longer exists on the NAS.",
                              recovery: "Refresh to see the current contents.")
        case .invalidName:
            ErrorPresentation(title: "Invalid name",
                              message: "DSM doesn’t allow this name.",
                              recovery: "Avoid characters such as / \\ : * ? \" < > | and try again.")
        case .insufficientNASStorage:
            ErrorPresentation(title: "Not enough space on the NAS",
                              message: "The destination volume or your quota is full.",
                              recovery: "Free up space on the NAS and try again.")
        case .insufficientLocalStorage:
            ErrorPresentation(title: "Not enough space on this Mac",
                              message: "The download destination is full.",
                              recovery: "Free up space or choose another folder.")
        case .localDestinationUnavailable:
            ErrorPresentation(title: "Destination unavailable",
                              message: "NAS Guy can no longer write to the chosen folder.",
                              recovery: "Choose the destination folder again.")
        case .localFileUnreadable(let name):
            ErrorPresentation(title: "Can’t read “\(name)”",
                              message: "The file couldn’t be opened for reading.",
                              recovery: "Check the file’s permissions and try again.")
        case .unsafeRemotePath:
            ErrorPresentation(title: "Unsafe file name",
                              message: "The NAS provided a name that would have been saved outside the destination folder, so it was skipped.",
                              recovery: nil)
        case .cancelled:
            ErrorPresentation(title: "Cancelled", message: "The operation was cancelled.", recovery: nil)
        case .partialCompletion(let succeeded, let failed):
            ErrorPresentation(title: "Some items didn’t finish",
                              message: "\(succeeded) succeeded and \(failed) failed.",
                              recovery: "Review the failed items and try them again.")
        case .server(let code, let api):
            ErrorPresentation(title: "The NAS reported a problem",
                              message: DSMErrorCodes.explanation(code: code, api: api) ?? "DSM returned error \(code).",
                              recovery: "Try again. If it keeps happening, export diagnostics from Settings.")
        }
    }
}

extension Error {
    /// Maps arbitrary errors (URLError, CancellationError, CocoaError) into the
    /// app's typed error model.
    var asDSMError: DSMError {
        if let error = self as? DSMError { return error }
        if self is CancellationError { return .cancelled }
        if let urlError = self as? URLError {
            switch urlError.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost,
                 .resourceUnavailable, .cannotLoadFromNetwork: return .nasUnreachable
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot: return .nasUnreachable
            case .cannotWriteToFile: return .localDestinationUnavailable
            case .badServerResponse, .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse:
                return .malformedResponse("Bad server response")
            default: return .nasUnreachable
            }
        }
        let nsError = self as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileWriteOutOfSpaceError: return .insufficientLocalStorage
            case NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError, NSFileNoSuchFileError: return .localDestinationUnavailable
            case NSFileReadNoPermissionError, NSFileReadNoSuchFileError: return .localFileUnreadable(name: "file")
            case NSUserCancelledError: return .cancelled
            default: break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain, nsError.code == Int(ENOSPC) { return .insufficientLocalStorage }
        return .nasUnreachable
    }
}
