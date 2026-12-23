import Foundation
import Observation

/// Saved NAS profiles and everything secret about them. This is the only
/// store that reads or writes the vault.
@MainActor
@Observable
final class ConnectionStore {
    @ObservationIgnored let environment: AppEnvironment
    private(set) var profiles: [NASProfile] = []
    private(set) var lastActiveProfileID: UUID?
    private(set) var recentDestinations: [String] = []
    private(set) var lastVisitedFolders: [UUID: String] = [:]
    /// Passwords for profiles that don't remember them, kept only for this
    /// process's lifetime.
    @ObservationIgnored private var sessionPasswords: [UUID: Secret] = [:]
    /// Bumped whenever vault contents change so Settings re-reads status.
    private(set) var vaultRevision = 0

    init(environment: AppEnvironment) {
        self.environment = environment
        let snapshot = environment.repository.load()
        profiles = snapshot.profiles
        lastActiveProfileID = snapshot.lastActiveProfileID
        recentDestinations = snapshot.recentDownloadDestinations
        lastVisitedFolders = snapshot.lastVisitedFolders
    }

    func profile(_ id: UUID?) -> NASProfile? {
        guard let id else { return nil }
        return profiles.first { $0.id == id }
    }

    // MARK: Persistence

    private func persist() {
        environment.repository.save(ProfileRepository.Snapshot(
            profiles: profiles, lastActiveProfileID: lastActiveProfileID,
            recentDownloadDestinations: recentDestinations, lastVisitedFolders: lastVisitedFolders))
    }

    func upsert(_ profile: NASProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        persist()
    }

    func setLastActive(_ id: UUID?) {
        lastActiveProfileID = id
        persist()
    }

    func rememberDestination(_ destination: String) {
        recentDestinations.removeAll { $0 == destination }
        recentDestinations.insert(destination, at: 0)
        recentDestinations = Array(recentDestinations.prefix(8))
        persist()
    }

    func rememberFolder(_ path: String, for profileID: UUID) {
        guard lastVisitedFolders[profileID] != path else { return }
        lastVisitedFolders[profileID] = path
        persist()
    }

    // MARK: Secrets

    func password(for id: UUID) -> Secret? {
        if let secret = sessionPasswords[id] { return secret }
        guard profile(id)?.rememberPassword == true, let stored = environment.vault.string(.password, profileID: id) else { return nil }
        return Secret(stored)
    }

    func deviceToken(for id: UUID) -> String? { environment.vault.string(.deviceToken, profileID: id) }
    func pinnedFingerprint(for id: UUID) -> String? { environment.vault.string(.certificatePin, profileID: id) }

    func hasStoredPassword(_ id: UUID) -> Bool { _ = vaultRevision; return environment.vault.contains(.password, profileID: id) }
    func hasDeviceToken(_ id: UUID) -> Bool { _ = vaultRevision; return environment.vault.contains(.deviceToken, profileID: id) }
    func hasPin(_ id: UUID) -> Bool { _ = vaultRevision; return environment.vault.contains(.certificatePin, profileID: id) }

    /// Stores credentials after a successful sign-in, honoring "Remember
    /// password" exactly: when it's off, nothing is written and any
    /// previously stored password is removed.
    /// Saves what the user asked to keep. Returns false when the Keychain
    /// refused the password; it's then kept in memory for this session so
    /// reconnects still work, and the caller tells the user.
    @discardableResult
    func storeCredentials(for profile: NASProfile, password: Secret, deviceToken: String?) -> Bool {
        var saved = true
        if profile.rememberPassword {
            do {
                try password.withValue { try environment.vault.setString($0, item: .password, profileID: profile.id) }
                sessionPasswords[profile.id] = nil
            } catch {
                saved = false
                sessionPasswords[profile.id] = password
            }
        } else {
            try? environment.vault.delete(.password, profileID: profile.id)
            sessionPasswords[profile.id] = password
        }
        if profile.trustThisMac, let deviceToken {
            try? environment.vault.setString(deviceToken, item: .deviceToken, profileID: profile.id)
        }
        vaultRevision += 1
        return saved
    }

    func storePin(_ fingerprint: String, for id: UUID) {
        try? environment.vault.setString(Fingerprint.normalize(fingerprint), item: .certificatePin, profileID: id)
        vaultRevision += 1
    }

    func forgetPassword(_ id: UUID) {
        try? environment.vault.delete(.password, profileID: id)
        sessionPasswords[id]?.wipe()
        sessionPasswords[id] = nil
        if var profile = profile(id) {
            profile.rememberPassword = false
            upsert(profile)
        }
        vaultRevision += 1
    }

    /// Forgets who signs in to this NAS: the saved password, the trusted-device
    /// token, and the username. The NAS itself (address, certificate pin, and
    /// settings) stays, ready for another account.
    func forgetUser(_ id: UUID) {
        try? environment.vault.delete(.password, profileID: id)
        try? environment.vault.delete(.deviceToken, profileID: id)
        sessionPasswords[id]?.wipe()
        sessionPasswords[id] = nil
        if var profile = profile(id) {
            profile.username = ""
            upsert(profile)
        }
        vaultRevision += 1
    }

    /// Clears the in-memory password for a profile that doesn't remember it (sign out).
    func clearSessionPassword(_ id: UUID) {
        sessionPasswords[id]?.wipe()
        sessionPasswords[id] = nil
    }

    func removeDeviceToken(_ id: UUID) {
        try? environment.vault.delete(.deviceToken, profileID: id)
        if var profile = profile(id) {
            profile.trustThisMac = false
            upsert(profile)
        }
        vaultRevision += 1
    }

    func removePin(_ id: UUID) {
        try? environment.vault.delete(.certificatePin, profileID: id)
        vaultRevision += 1
    }

    /// Removes a profile and every related Keychain record and local metadata.
    func remove(_ id: UUID) {
        environment.vault.deleteAll(profileID: id)
        sessionPasswords[id]?.wipe()
        sessionPasswords[id] = nil
        profiles.removeAll { $0.id == id }
        lastVisitedFolders[id] = nil
        if lastActiveProfileID == id { lastActiveProfileID = profiles.first?.id }
        persist()
        vaultRevision += 1
    }

    // MARK: Flows

    func makeFlow(purpose: ConnectionFlow.Purpose, draft: ConnectionDraft? = nil) -> ConnectionFlow {
        let initial: ConnectionDraft
        if let draft {
            initial = draft
        } else if case .reconnect(let id) = purpose, let profile = profile(id) {
            initial = ConnectionDraft(profile: profile)
        } else {
            initial = ConnectionDraft()
        }
        return ConnectionFlow(purpose: purpose, draft: initial, store: self, service: environment.connectionService)
    }

    /// Diagnostic summary with no hostnames, usernames, or IDs.
    var diagnosticProfiles: [DiagnosticsReport.ProfileSummary] {
        profiles.map {
            DiagnosticsReport.ProfileSummary(method: $0.method.rawValue, usesHTTP: $0.allowInsecureHTTP, hasPin: hasPin($0.id),
                                             hasDeviceToken: hasDeviceToken($0.id), remembersPassword: $0.rememberPassword)
        }
    }
}

/// Form fields for adding or editing a connection.
struct ConnectionDraft: Equatable {
    var profileID = UUID()
    var displayName = ""
    var method: ConnectionMethod = .direct
    var address = ""
    var port = NASProfile.defaultHTTPSPort
    var username = ""
    var password = ""
    var rememberPassword = true
    var trustThisMac = false
    var allowInsecureHTTP = false
    var acknowledgedInsecureHTTP = false
    var isExisting = false

    init() {}

    init(profile: NASProfile) {
        profileID = profile.id
        displayName = profile.displayName
        method = profile.method
        address = profile.address
        port = profile.port
        username = profile.username
        rememberPassword = profile.rememberPassword
        trustThisMac = profile.trustThisMac
        allowInsecureHTTP = profile.allowInsecureHTTP
        acknowledgedInsecureHTTP = profile.allowInsecureHTTP
        isExisting = true
    }

    enum Field: Hashable { case name, address, port, username, password, insecure }

    func issues(requirePassword: Bool) -> [Field: String] {
        var result: [Field: String] = [:]
        if let issue = ProfileValidation.addressIssue(address, method: method) { result[.address] = issue.message }
        if method.usesPort, let issue = ProfileValidation.portIssue(port) { result[.port] = issue.message }
        if username.trimmingCharacters(in: .whitespaces).isEmpty { result[.username] = ProfileValidation.Issue.missingUsername.message }
        if requirePassword, password.isEmpty { result[.password] = ProfileValidation.Issue.missingPassword.message }
        if allowInsecureHTTP {
            if !acknowledgedInsecureHTTP { result[.insecure] = ProfileValidation.Issue.insecureHTTPNotAcknowledged.message }
            else if method == .quickConnect || !AddressClassifier.isLocal(NASProfile.normalize(address: address, method: method)) {
                result[.insecure] = "HTTP is only available for addresses on your local network."
            }
        }
        return result
    }

    /// A readable default name: the first label of a hostname ("diskstation"),
    /// or the whole address for IPs and QuickConnect IDs.
    static func defaultName(for address: String, method: ConnectionMethod) -> String {
        let isIP = address.contains(":") || address.split(separator: ".").allSatisfy { Int($0) != nil }
        if method == .quickConnect || isIP { return address }
        let first = address.split(separator: ".").first.map(String.init) ?? address
        return first.prefix(1).uppercased() + first.dropFirst()
    }

    func makeProfile(existing: NASProfile?) -> NASProfile {
        let normalized = NASProfile.normalize(address: address, method: method)
        let name = displayName.trimmingCharacters(in: .whitespaces)
        var profile = existing ?? NASProfile(id: profileID, displayName: "", method: method, address: normalized, username: "")
        profile.displayName = name.isEmpty ? ConnectionDraft.defaultName(for: normalized, method: method) : name
        profile.method = method
        profile.address = normalized
        profile.port = method.usesPort ? port : NASProfile.defaultHTTPSPort
        profile.username = username.trimmingCharacters(in: .whitespaces)
        profile.rememberPassword = rememberPassword
        profile.trustThisMac = trustThisMac
        profile.allowInsecureHTTP = allowInsecureHTTP && acknowledgedInsecureHTTP && method != .quickConnect
        return profile
    }
}
