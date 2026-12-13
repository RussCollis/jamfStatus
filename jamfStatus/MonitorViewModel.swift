import SwiftUI
import OSLog

// MARK: - ParsedNotification

struct ParsedNotification: Identifiable {
    let id = UUID()
    let displayTitle: String
    let key: String
    /// Identity that stays the same as the notification counts down (excludes day counts),
    /// so an acknowledgement survives the title changing from "12 days" to "11 days".
    let stableIdentity: String
    /// Certificate expiry/revocation notifications re-alert daily even after being acknowledged.
    let isCertificate: Bool
    /// Raw Jamf Pro notification type and params, used by Expiry Watch.
    let type: String
    let params: [String: String]

    /// Params that change from day to day and must not be part of the identity.
    private static let volatileParams: Set<String> = ["days", "validDays"]

    init?(raw: [String: Any]) {
        guard let alertTitle = raw["type"] as? String else { return nil }
        let titleKey = JamfNotification.key[alertTitle] ?? "Unknown"
        var title = JamfNotification.displayTitle[titleKey] ?? alertTitle

        switch titleKey {
        case "CERT_WILL_EXPIRE", "CERT_EXPIRED":
            let certType = JamfNotification.humanReadable[alertTitle] ?? alertTitle
            title = title.replacingOccurrences(of: "{{certType}}", with: certType)
        default: break
        }

        let params = raw["params"] as? [String: Any] ?? [:]
        for (k, v) in params {
            title = title.replacingOccurrences(of: "{{\(k)}}", with: "\(v)")
        }

        let stableParams = params
            .filter { !Self.volatileParams.contains($0.key) }
            .map { "\($0.key)=\($0.value)" }
            .sorted()
            .joined(separator: ",")

        self.displayTitle   = title
        self.key            = titleKey
        self.stableIdentity = "\(alertTitle)|\(stableParams)"
        self.type           = alertTitle
        self.params         = params.mapValues { "\($0)" }

        let kind = "\(alertTitle) \(titleKey)"
        self.isCertificate = (kind.contains("CERT") || kind.contains("BUILT_IN_CA"))
            && (kind.contains("EXPIR") || kind.contains("REVOKED"))
    }
}

// MARK: - InstanceStatus

/// Latest polled state for a single Jamf Pro instance.
struct InstanceStatus {
    var connection: MonitorViewModel.ConnectionStatus = .unknown
    var authMessage: String = ""
    var notifications: [ParsedNotification] = []
    var healthStatus: HealthStatus?
}

// MARK: - MonitorViewModel

@MainActor
final class MonitorViewModel: ObservableObject {

    @Published var menuBarIconName: String = "cloudStatus-green"
    @Published private(set) var instances: [JamfInstance] = []
    @Published private(set) var statuses: [UUID: InstanceStatus] = [:]

    enum ConnectionStatus { case unknown, connected, failed }

    private var prevState: String = "cloudStatus-green"
    private var monitorTask: Task<Void, Never>?
    private var alertPanel: StatusAlertPanel?

    // Instance notification popup: repeats every 15 minutes until acknowledged or snoozed.
    private let instanceAlertRepeatInterval: TimeInterval = 15 * 60
    private let instanceAlertSnoozeInterval: TimeInterval = 60 * 60
    private var instanceAlertTask: Task<Void, Never>?
    private var instanceAlertPanel: InstanceAlertPanel?
    private var instanceAlertLastShown: Date?
    private var instanceAlertShownSignatures: Set<String> = []
    private var instanceAlertSnoozedUntil: [UUID: Date] = [:]
    /// Instances shown when the popup was opened from the menu; nil for the automatic popup.
    private var instanceAlertManualIds: [UUID]?
    /// Notifications the user has acknowledged, persisted so they stay quiet across relaunches.
    @Published private(set) var acknowledgedAlerts: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "acknowledgedNotifications") ?? [])

    /// Latest Jamf Cloud status icon, combined with instance alerts to pick the menu bar icon.
    private var cloudIconState: String = "cloudStatus-green"

    // Expiry Watch
    /// Renewal dates read from each instance's Jamf Pro API.
    @Published private(set) var fetchedExpiries: [UUID: [ExpiryItem]] = [:]
    /// Renewal dates entered by hand (API client secrets, exact APNs date, etc.).
    @Published private(set) var manualExpiries: [ManualExpiry] = ManualExpiryStore.load()
    @Published private(set) var expiryLastChecked: [UUID: Date] = [:]
    @Published private(set) var isRefreshingExpiries = false
    /// Categories the API couldn't read for each instance; notifications fill these in.
    private var expiryUnavailable: [UUID: Set<ExpiryCategory>] = [:]
    private var expiryAlertPanel: ExpiryAlertPanel?

    /// Credentials for each instance, loaded from the keychain once and kept in memory.
    private var credentials: [UUID: (username: String, password: String)] = [:]

    private let fm = FileManager.default
    private let launchAgentPath = NSHomeDirectory() + "/Library/LaunchAgents/com.jamf.cloudmonitor.plist"

    init() {
        if UserDefaults.standard.object(forKey: "pollingInterval") == nil {
            UserDefaults.standard.set(300, forKey: "pollingInterval")
        }
        if UserDefaults.standard.object(forKey: "hideUntilStatusChange") == nil {
            UserDefaults.standard.set(true, forKey: "hideUntilStatusChange")
        }
        if UserDefaults.standard.object(forKey: "hideMenubarIcon") == nil {
            UserDefaults.standard.set(false, forKey: "hideMenubarIcon")
        }
        if UserDefaults.standard.object(forKey: "launchAgent") == nil {
            UserDefaults.standard.set(false, forKey: "launchAgent")
        }

        let os = ProcessInfo().operatingSystemVersion
        writeToLog.message(stringOfText: [""])
        writeToLog.message(stringOfText: ["================================================================"])
        writeToLog.message(stringOfText: ["    \(AppInfo.displayname) Version: \(AppInfo.version) build: \(AppInfo.build)"])
        writeToLog.message(stringOfText: ["         macOS Version: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"])
        writeToLog.message(stringOfText: ["================================================================"])

        instances = JamfInstanceStore.load()
        if instances.isEmpty {
            writeToLog.message(stringOfText: ["[Auth] No Jamf Pro instances configured"])
        }
        for instance in instances {
            loadCredentials(for: instance)
        }

        startMonitoring()
    }

    // MARK: - Instance state

    func status(for instanceId: UUID) -> InstanceStatus {
        statuses[instanceId] ?? InstanceStatus()
    }

    // MARK: - Monitor loop

    func startMonitoring() {
        monitorTask?.cancel()
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                let interval = max(
                    UserDefaults.standard.integer(forKey: "pollingInterval"), 60
                )
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            }
        }

        // Check every minute whether the instance notification popup is due,
        // independent of the (possibly longer) polling interval.
        instanceAlertTask?.cancel()
        instanceAlertTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                self?.checkInstanceAlerts()
                // Countdowns move into a new band at midnight, not only when polled
                self?.checkExpiryAlerts()
            }
        }
    }

    private func tick() async {
        // Poll every instance concurrently; network waits don't block the main actor.
        await withTaskGroup(of: Void.self) { group in
            for instance in instances {
                group.addTask { await self.refresh(instance) }
            }
        }
        cloudIconState = (try? await getCloudStatus()) ?? "cloudStatus-green"
        updateMenuBarIcon()
        checkInstanceAlerts()
        checkExpiryAlerts()
    }

    private func refresh(_ instance: JamfInstance) async {
        Logger.check.info("checking server: \(instance.url, privacy: .public)")

        guard let creds = credentials[instance.id] else {
            setStatus(InstanceStatus(connection: .failed, authMessage: "No credentials saved"), for: instance.id)
            return
        }

        let token = await TokenManager.shared.validToken(
            for: instance,
            username: creds.username.lowercased(),
            password: creds.password
        )
        guard token.authMessage == "success" else {
            setStatus(InstanceStatus(connection: .failed, authMessage: token.authMessage), for: instance.id)
            return
        }

        if let version = await fetchJamfProVersion(instance, token: token.token) {
            resetAcknowledgementsIfUpgraded(instance, version: version)
        }

        var newStatus = InstanceStatus(connection: .connected, authMessage: "success")
        // A failed notifications request keeps the last known list rather than clearing it
        newStatus.notifications = await fetchNotifications(instance, token: token.token)
            ?? status(for: instance.id).notifications
        newStatus.healthStatus  = await fetchHealthStatus(instance, token: token.token)
        setStatus(newStatus, for: instance.id)

        // Renewal dates change rarely, so they're read every few hours rather than every poll
        let lastChecked = expiryLastChecked[instance.id] ?? .distantPast
        if ExpiryWatch.isEnabled, Date().timeIntervalSince(lastChecked) >= ExpiryWatch.refreshInterval {
            await fetchExpiries(instance, token: token.token)
        }
    }

    private func setStatus(_ status: InstanceStatus, for instanceId: UUID) {
        // Ignore results for an instance that was removed while it was being polled
        guard let instance = instances.first(where: { $0.id == instanceId }) else { return }
        statuses[instanceId] = status

        // Acknowledgements are kept even if a notification drops out of the list, so it stays
        // quiet if it comes back. They are only cleared when the Jamf Pro version changes.
        if status.connection == .connected {
            migrateLegacyAcknowledgements(status.notifications, instance: instance)
            pruneExpiredCertificateAcknowledgements()
        }
        updateMenuBarIcon()
    }

    // MARK: - Notifications

    /// Returns nil when the request fails, so a failed poll isn't mistaken for "no notifications".
    private func fetchNotifications(_ instance: JamfInstance, token: String) async -> [ParsedNotification]? {
        do {
            let alerts = try await UapiCall().get(serverUrl: instance.url, token: token, endpoint: "v1/notifications")
            return alerts.compactMap { ParsedNotification(raw: $0) }
        } catch UapiError.unauthorized {
            await TokenManager.shared.invalidate(instance.id)
        } catch {
            Logger.jpapi.info("[\(instance.displayName, privacy: .public)] notifications request failed: \(error.localizedDescription, privacy: .public)")
        }
        return nil
    }

    // MARK: - Jamf Pro version

    private func fetchJamfProVersion(_ instance: JamfInstance, token: String) async -> String? {
        guard let url = URL(string: "\(instance.url)/api/v1/jamf-pro-version") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod  = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.userAgentHeader, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? String, !version.isEmpty else {
            Logger.jpapi.info("[\(instance.displayName, privacy: .public)] Jamf Pro version request failed")
            return nil
        }
        return version
    }

    /// Notifications are shown once per Jamf Pro version: when an instance's version changes,
    /// its acknowledgements are cleared so outstanding notifications alert once more.
    private func resetAcknowledgementsIfUpgraded(_ instance: JamfInstance, version: String) {
        let defaultsKey = "acknowledgedJamfProVersions"
        var versions = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        let previous = versions[instance.id.uuidString]
        guard previous != version else { return }

        if let previous {
            let prefix = instance.id.uuidString + "|"
            let cleared = acknowledgedAlerts.filter { $0.hasPrefix(prefix) }
            if !cleared.isEmpty {
                acknowledgedAlerts.subtract(cleared)
                saveAcknowledgedAlerts()
            }
            writeToLog.message(stringOfText: ["[Alert] \(instance.displayName) Jamf Pro version changed from \(previous) to \(version); notification acknowledgements reset"])
        }
        versions[instance.id.uuidString] = version
        UserDefaults.standard.set(versions, forKey: defaultsKey)
    }

    // MARK: - Cloud status

    private func getCloudStatus() async throws -> String {
        // Debug override: load from local file instead of network
        let data: Data
        if let testPath = UserDefaults.standard.string(forKey: "debugCloudStatusFile") {
            guard let fileData = try? Data(contentsOf: URL(fileURLWithPath: testPath)) else {
                return "cloudStatus-green"
            }
            data = fileData
        } else {
            // Only check Jamf Cloud status once at least one instance is reachable
            guard statuses.values.contains(where: { $0.connection == .connected }) else {
                return "cloudStatus-green"
            }

            let apiUrl = "\(Preferences.baseUrl)/api/v2/components.json"
            guard let url = URL(string: apiUrl) else { return "cloudStatus-green" }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            let config = URLSessionConfiguration.default
            config.httpAdditionalHeaders = [
                "Accept": "application/json",
                "User-Agent": AppInfo.userAgentHeader
            ]
            let session = URLSession(configuration: config)
            let (networkData, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw HealthStatusError.invalidResponse
            }
            data = networkData
        }

        var operational = [String](), warning = [String](), critical = [String]()
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let components = json["components"] as? [[String: Any]] {
            for c in components {
                guard let name   = c["name"]   as? String,
                      let status = c["status"] as? String else { continue }
                switch status {
                case "major_outage":          critical.append("\(name): Major Outage")
                case "partial_outage":        warning.append("\(name): Partial Outage")
                case "degraded_performance":  warning.append("\(name): Degraded Performance")
                default:                      operational.append("\(name): Operational")
                }
            }
        }

        let hideUntilChange = UserDefaults.standard.bool(forKey: "hideUntilStatusChange")

        if !critical.isEmpty {
            let body = critical.map { "    \($0)" }.joined(separator: "\n")
            maybeShowAlert(
                header: "Jamf Cloud Critical Issue Alert",
                message: "Please be aware there is a major issue that may affect your Jamf Cloud instance.\n\(body)",
                state: "cloudStatus-red",
                hideUntilChange: hideUntilChange
            )
            return "cloudStatus-red"
        } else if !warning.isEmpty {
            let body = warning.map { "    \($0)" }.joined(separator: "\n")
            maybeShowAlert(
                header: "Jamf Cloud Minor Issue Alert",
                message: "Please be aware there is a minor issue that may affect your Jamf Cloud instance.\n\(body)",
                state: "cloudStatus-yellow",
                hideUntilChange: hideUntilChange
            )
            return "cloudStatus-yellow"
        } else {
            maybeShowAlert(
                header: "Notice",
                message: "\nJamf Cloud: All systems go.",
                state: "cloudStatus-green",
                hideUntilChange: hideUntilChange
            )
            return "cloudStatus-green"
        }
    }

    private func maybeShowAlert(header: String, message: String, state: String, hideUntilChange: Bool) {
        let stateChanged = prevState != state
        let shouldShow   = stateChanged || (!hideUntilChange && prevState != "cloudStatus-green")
        if shouldShow {
            writeToLog.message(stringOfText: ["[Alert] \(header): \(message)"])
            alertPanel?.orderOut(nil)
            alertPanel = StatusAlertPanel(header: header, message: message, alertState: state)
            alertPanel?.showOnActiveScreen()
        }
        prevState = state
    }

    // MARK: - Instance notification popup

    /// Certificate notifications include today's date, so an acknowledgement only lasts for
    /// the day and they alert again daily. Yesterday's acknowledgement is pruned as stale.
    private func alertSignature(_ note: ParsedNotification, instance: JamfInstance) -> String {
        let base = "\(instance.id.uuidString)|\(note.key)|\(note.stableIdentity)"
        guard note.isCertificate else { return base }
        return base + "|" + Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    /// Drops certificate acknowledgements from previous days so they don't accumulate.
    private func pruneExpiredCertificateAcknowledgements() {
        let today = "|" + Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let expired = acknowledgedAlerts.filter {
            $0.range(of: #"\|\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil && !$0.hasSuffix(today)
        }
        guard !expired.isEmpty else { return }
        acknowledgedAlerts.subtract(expired)
        saveAcknowledgedAlerts()
    }

    /// Converts acknowledgements saved with the old title-based signature to the stable one,
    /// so notifications acknowledged before this change stay acknowledged.
    private func migrateLegacyAcknowledgements(_ notes: [ParsedNotification], instance: JamfInstance) {
        var changed = false
        for note in notes {
            let legacy = "\(instance.id.uuidString)|\(note.key)|\(note.displayTitle)"
            if acknowledgedAlerts.contains(legacy) {
                acknowledgedAlerts.remove(legacy)
                acknowledgedAlerts.insert(alertSignature(note, instance: instance))
                changed = true
            }
        }
        if changed { saveAcknowledgedAlerts() }
    }

    private func saveAcknowledgedAlerts() {
        UserDefaults.standard.set(Array(acknowledgedAlerts), forKey: "acknowledgedNotifications")
        updateMenuBarIcon()
    }

    func isAcknowledged(_ note: ParsedNotification, instance: JamfInstance) -> Bool {
        acknowledgedAlerts.contains(alertSignature(note, instance: instance))
    }

    /// True when the instance has notifications the user hasn't acknowledged yet.
    func hasUnacknowledgedAlerts(_ instance: JamfInstance) -> Bool {
        status(for: instance.id).notifications.contains { !isAcknowledged($0, instance: instance) }
    }

    /// Unacknowledged notifications per instance, skipping instances that are snoozed.
    private func pendingInstanceAlerts() -> (groups: [InstanceAlertGroup], signatures: Set<String>) {
        let now = Date()
        var groups: [InstanceAlertGroup] = []
        var signatures: Set<String> = []
        for instance in instances {
            if let snoozedUntil = instanceAlertSnoozedUntil[instance.id], now < snoozedUntil { continue }
            let pending = status(for: instance.id).notifications.filter {
                !acknowledgedAlerts.contains(alertSignature($0, instance: instance))
            }
            guard !pending.isEmpty else { continue }
            let groupSignatures = Set(pending.map { alertSignature($0, instance: instance) })
            groups.append(InstanceAlertGroup(id: instance.id,
                                             instanceName: instance.displayName,
                                             items: pending.map { InstanceAlertItem(title: $0.displayTitle, acknowledged: false) },
                                             signatures: groupSignatures))
            signatures.formUnion(groupSignatures)
        }
        return (groups, signatures)
    }

    /// Shows the popup when there are unacknowledged, unsnoozed notifications and either
    /// 15 minutes have passed since it was last shown or a new notification has appeared.
    private func checkInstanceAlerts() {
        let pending = pendingInstanceAlerts()
        guard !pending.groups.isEmpty else {
            // Leave a popup the user opened from the menu alone
            if instanceAlertManualIds == nil {
                instanceAlertPanel?.orderOut(nil)
            }
            if instances.allSatisfy({ status(for: $0.id).notifications.isEmpty }) {
                instanceAlertLastShown = nil
                instanceAlertShownSignatures = []
            }
            return
        }

        let hasNew = !pending.signatures.isSubset(of: instanceAlertShownSignatures)
        let isDue  = instanceAlertLastShown.map { Date().timeIntervalSince($0) >= instanceAlertRepeatInterval } ?? true
        guard hasNew || isDue else { return }

        writeToLog.message(stringOfText: ["[Alert] Jamf Pro notifications:"] + pending.groups.flatMap { group in
            group.items.map { "    \(group.instanceName): \($0.title)" }
        })

        presentInstanceAlert(groups: pending.groups, manualIds: nil)
        instanceAlertLastShown = Date()
        instanceAlertShownSignatures.formUnion(pending.signatures)
    }

    /// Opens the popup from the menu for one instance (or all instances with notifications when nil).
    /// Unlike the automatic popup it ignores snoozes and also lists acknowledged notifications.
    func showInstanceAlert(for instanceId: UUID? = nil) {
        let ids = instanceId.map { [$0] } ?? instances.map(\.id)
        let groups = allInstanceAlertGroups(for: ids)
        guard !groups.isEmpty else { return }
        presentInstanceAlert(groups: groups, manualIds: ids)
    }

    private func presentInstanceAlert(groups: [InstanceAlertGroup], manualIds: [UUID]?) {
        instanceAlertPanel?.orderOut(nil)
        instanceAlertManualIds = manualIds
        instanceAlertPanel = InstanceAlertPanel(
            groups: groups,
            actions: InstanceAlertPanel.Actions(
                ignore:         { [weak self] id in self?.ignoreInstanceAlerts([id]) },
                acknowledge:    { [weak self] id in self?.acknowledgeInstanceAlerts([id]) },
                ignoreAll:      { [weak self] in self?.ignoreInstanceAlerts(nil) },
                acknowledgeAll: { [weak self] in self?.acknowledgeInstanceAlerts(nil) }
            )
        )
        instanceAlertPanel?.showOnActiveScreen()
    }

    /// Every notification for the given instances, with acknowledgement state.
    private func allInstanceAlertGroups(for ids: [UUID]) -> [InstanceAlertGroup] {
        instances.filter { ids.contains($0.id) }.compactMap { instance in
            let notes = status(for: instance.id).notifications
            guard !notes.isEmpty else { return nil }
            let unacknowledged = notes.filter { !isAcknowledged($0, instance: instance) }
            return InstanceAlertGroup(
                id: instance.id,
                instanceName: instance.displayName,
                items: notes.map { InstanceAlertItem(title: $0.displayTitle, acknowledged: isAcknowledged($0, instance: instance)) },
                signatures: Set(unacknowledged.map { alertSignature($0, instance: instance) })
            )
        }
    }

    /// Snoozes the popup for the given instances (nil = all currently listed) for 1 hour.
    private func ignoreInstanceAlerts(_ ids: [UUID]?) {
        let displayed = instanceAlertManualIds.map { allInstanceAlertGroups(for: $0) } ?? pendingInstanceAlerts().groups
        let targets = ids ?? displayed.filter(\.needsAttention).map(\.id)
        let until = Date().addingTimeInterval(instanceAlertSnoozeInterval)
        for id in targets {
            instanceAlertSnoozedUntil[id] = until
            let name = instances.first { $0.id == id }?.displayName ?? id.uuidString
            writeToLog.message(stringOfText: ["[Alert] \(name) notifications ignored for 1 hour"])
        }
        refreshVisibleInstanceAlert()
    }

    /// Acknowledges the listed notifications for the given instances (nil = all currently listed).
    private func acknowledgeInstanceAlerts(_ ids: [UUID]?) {
        let displayed = instanceAlertManualIds.map { allInstanceAlertGroups(for: $0) } ?? pendingInstanceAlerts().groups
        for group in displayed where (ids?.contains(group.id) ?? true) && !group.signatures.isEmpty {
            acknowledgedAlerts.formUnion(group.signatures)
            writeToLog.message(stringOfText: ["[Alert] \(group.instanceName) notifications acknowledged"])
        }
        saveAcknowledgedAlerts()
        refreshVisibleInstanceAlert()
    }

    /// Removes handled servers from the open popup, closing it when none remain.
    /// A popup opened from the menu stays open and shows handled notifications as acknowledged.
    private func refreshVisibleInstanceAlert() {
        if let manualIds = instanceAlertManualIds {
            let groups = allInstanceAlertGroups(for: manualIds)
            if groups.isEmpty {
                instanceAlertPanel?.orderOut(nil)
            } else {
                instanceAlertPanel?.update(groups: groups)
            }
            return
        }
        let pending = pendingInstanceAlerts()
        if pending.groups.isEmpty {
            instanceAlertPanel?.orderOut(nil)
        } else {
            instanceAlertPanel?.update(groups: pending.groups)
        }
    }

    /// Menu bar icon reflects the worst of the Jamf Cloud status, unacknowledged instance
    /// notifications and (optionally) Expiry Watch: red at 7 days or less, yellow at 30 or less.
    private func updateMenuBarIcon() {
        let hasInstanceAlerts = instances.contains { hasUnacknowledgedAlerts($0) }
        var result = hasInstanceAlerts ? "cloudStatus-red" : cloudIconState
        if ExpiryWatch.isEnabled, ExpiryWatch.affectsIcon, result != "cloudStatus-red",
           let worst = allExpiries.map(\.level).max() {
            if worst >= .critical {
                result = "cloudStatus-red"
            } else if worst >= .warning {
                result = "cloudStatus-yellow"
            }
        }
        let style = UserDefaults.standard.string(forKey: "menuIconStyle") ?? "color"
        if style == "color" || result == "cloudStatus-green" {
            menuBarIconName = result
        } else {
            menuBarIconName = result == "cloudStatus-yellow" ? "cloudStatus-yellow1" : "cloudStatus-red1"
        }
    }

    // MARK: - Expiry Watch

    private func fetchExpiries(_ instance: JamfInstance, token: String) async {
        do {
            let result = try await ExpiryFetcher(instance: instance, token: token).fetch()
            // Ignore results for an instance that was removed while it was being read
            guard instances.contains(where: { $0.id == instance.id }) else { return }
            fetchedExpiries[instance.id]   = result.items
            expiryUnavailable[instance.id] = result.unavailable
            expiryLastChecked[instance.id] = Date()
            if !result.unavailable.isEmpty {
                let names = result.unavailable.map(\.title).sorted().joined(separator: ", ")
                writeToLog.message(stringOfText: ["[Expiry] \(instance.displayName): couldn't read \(names) from the API; using Jamf Pro notifications for these"])
            }
        } catch {
            await TokenManager.shared.invalidate(instance.id)
        }
        updateMenuBarIcon()
    }

    /// Re-reads renewal dates from every instance now (the Refresh button).
    func refreshExpiriesNow() {
        guard !isRefreshingExpiries else { return }
        isRefreshingExpiries = true
        Task {
            await withTaskGroup(of: Void.self) { group in
                for instance in instances {
                    guard let creds = credentials[instance.id] else { continue }
                    group.addTask {
                        let token = await TokenManager.shared.validToken(
                            for: instance, username: creds.username.lowercased(), password: creds.password
                        )
                        guard token.authMessage == "success" else { return }
                        await self.fetchExpiries(instance, token: token.token)
                    }
                }
            }
            isRefreshingExpiries = false
            checkExpiryAlerts()
        }
    }

    /// Every watched renewal for one instance: API dates, notification-derived dates (always
    /// for APNs, otherwise only where the API couldn't be read) and manual reminders.
    func expiries(for instanceId: UUID) -> [ExpiryItem] {
        let manual = manualExpiries.filter { $0.instanceId == instanceId }
        let manualCategories = Set(manual.map(\.category))
        let unavailable = expiryUnavailable[instanceId] ?? []

        let fromNotifications = status(for: instanceId).notifications
            .compactMap { ExpiryItem(notification: $0, instanceId: instanceId) }
            .filter { $0.category == .apns || unavailable.contains($0.category) }
            // A date entered by hand is more exact than a notification's day count
            .filter { !manualCategories.contains($0.category) }

        let all = (fetchedExpiries[instanceId] ?? []) + fromNotifications + manual.map { $0.item() }
        var seen = Set<String>()
        return all
            .filter { $0.category.isEnabled && seen.insert($0.id).inserted }
            .sorted { $0.expires < $1.expires }
    }

    /// Manual reminders not tied to a configured instance.
    private var unassignedExpiries: [ExpiryItem] {
        let ids = Set(instances.map(\.id))
        return manualExpiries
            .filter { $0.instanceId.map { !ids.contains($0) } ?? true }
            .map { $0.item() }
            .sorted { $0.expires < $1.expires }
    }

    /// Every watched renewal, soonest first.
    var allExpiries: [ExpiryItem] {
        guard ExpiryWatch.isEnabled else { return [] }
        return (instances.flatMap { expiries(for: $0.id) } + unassignedExpiries)
            .sorted { $0.expires < $1.expires }
    }

    /// Renewals grouped by instance for the Expiry Watch window.
    var expirySections: [ExpirySection] {
        guard ExpiryWatch.isEnabled else { return [] }
        var sections = instances.compactMap { instance -> ExpirySection? in
            let items = expiries(for: instance.id)
            return items.isEmpty ? nil : ExpirySection(id: instance.id.uuidString, title: instance.displayName, items: items)
        }
        let other = unassignedExpiries
        if !other.isEmpty {
            sections.append(ExpirySection(id: "unassigned", title: "Other Reminders", items: other))
        }
        return sections
    }

    func instanceName(for id: UUID?) -> String {
        id.flatMap { id in instances.first { $0.id == id }?.displayName } ?? "Any server"
    }

    func addManualExpiry(_ expiry: ManualExpiry) {
        manualExpiries.append(expiry)
        ManualExpiryStore.save(manualExpiries)
        writeToLog.message(stringOfText: ["[Expiry] Added reminder: \(expiry.category.title) \(expiry.name) on \(expiry.expires.formatted(date: .abbreviated, time: .omitted))"])
        expirySettingsChanged()
    }

    func removeManualExpiry(id: UUID) {
        manualExpiries.removeAll { $0.id == id }
        ManualExpiryStore.save(manualExpiries)
        expirySettingsChanged()
    }

    /// Called when Expiry Watch settings change so menus, windows and the icon update.
    func expirySettingsChanged() {
        objectWillChange.send()
        updateMenuBarIcon()
        if ExpiryWatch.isEnabled {
            // Read dates for any instance that hasn't been checked yet (e.g. just turned on)
            if instances.contains(where: { expiryLastChecked[$0.id] == nil }) {
                refreshExpiriesNow()
            } else {
                checkExpiryAlerts()
            }
        }
    }

    /// Pops up once when a renewal enters the 60, 30 or 7 day band (or changes date). At 7 days
    /// or less, and once expired, it pops up again every day until renewed.
    private func checkExpiryAlerts() {
        guard ExpiryWatch.isEnabled else { return }
        let defaultsKey = "expiryWatchAlerted"
        let today = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let dayStyle = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        var alerted = Set(UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])

        let items = allExpiries
        let due = items.filter { $0.level >= .notice }.compactMap { item -> (ExpiryItem, String)? in
            var key = "\(item.id)|\(item.expires.formatted(dayStyle))|\(item.level.rawValue)"
            if item.level >= .critical { key += "|daily-" + today }
            return alerted.contains(key) ? nil : (item, key)
        }

        // Forget renewals that are gone and daily alerts from previous days
        let currentIds = Set(items.map(\.id))
        alerted = alerted.filter { key in
            let itemId = key.components(separatedBy: "|").prefix(3).joined(separator: "|")
            let staleDaily = key.contains("|daily-") && !key.hasSuffix("|daily-" + today)
            return currentIds.contains(itemId) && !staleDaily
        }

        if !due.isEmpty {
            let lines = due.map { item, _ in
                "\(instanceName(for: item.instanceId)): \(item.category.title) (\(item.displayName)) — \(item.countdownText), \(item.expires.formatted(date: .abbreviated, time: .omitted))"
            }
            writeToLog.message(stringOfText: ["[Expiry] Renewals due:"] + lines.map { "    \($0)" })

            let dueItems = due.map(\.0)
            let worst = dueItems.map(\.level).max() ?? .notice
            expiryAlertPanel?.orderOut(nil)
            expiryAlertPanel = ExpiryAlertPanel(
                header: worst >= .expired ? "Expiry Watch: Renewal Overdue" : "Expiry Watch: Renewal Due",
                items: dueItems,
                instanceName: { [names = Dictionary(uniqueKeysWithValues: instances.map { ($0.id, $0.displayName) })] id in
                    id.flatMap { names[$0] } ?? "Any server"
                }
            )
            expiryAlertPanel?.showOnActiveScreen()
            alerted.formUnion(due.map(\.1))
        }
        UserDefaults.standard.set(Array(alerted), forKey: defaultsKey)
    }

    // MARK: - Health status

    private func fetchHealthStatus(_ instance: JamfInstance, token: String) async -> HealthStatus? {
        guard let url = URL(string: "\(instance.url)/api/v1/health-status") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod  = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.userAgentHeader, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw HealthStatusError.invalidResponse }
            if http.statusCode == 401 {
                await TokenManager.shared.invalidate(instance.id)
                throw HealthStatusError.authenticationFailed
            }
            guard (200..<300).contains(http.statusCode) else { throw HealthStatusError.invalidResponse }

            let decoded = try JSONDecoder().decode(HealthStatus.self, from: data)
            Logger.check.info("[\(instance.displayName, privacy: .public)] health status updated")
            logHealthRateWarnings(decoded, instance: instance)
            return decoded
        } catch {
            Logger.check.info("[\(instance.displayName, privacy: .public)] health status request failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func logHealthRateWarnings(_ hs: HealthStatus, instance: JamfInstance) {
        for (label, api) in [("API", hs.api), ("UI", hs.ui), ("Enrollment", hs.enrollment),
                              ("Device", hs.device), ("Default", hs.healthStatusDefault)] {
            let mirror = Mirror(reflecting: api)
            let low = mirror.children.compactMap { child -> String? in
                guard let name = child.label, let rate = child.value as? Double, rate < 1.0 else { return nil }
                return "    \(name): \(rate)"
            }
            if !low.isEmpty {
                writeToLog.message(stringOfText: ["[\(instance.displayName)] \(label) rate warning:"] + low)
            }
        }
    }

    // MARK: - Instance management

    private func loadCredentials(for instance: JamfInstance) {
        let creds = Credentials().itemLookup(service: instance.url.fqdn, useApiClient: instance.useApiClient)
        if creds.count == 2 {
            credentials[instance.id] = (creds[0], creds[1])
            writeToLog.message(stringOfText: ["[Auth] Credentials loaded from keychain for \(instance.url.fqdn), auth mode: \(instance.useApiClient ? "API client" : "username/password")"])
        } else {
            credentials[instance.id] = nil
            writeToLog.message(stringOfText: ["[Auth] No credentials found in keychain for \(instance.url.fqdn)"])
        }
    }

    /// Credentials currently in use for a configured instance.
    func savedCredentials(for instanceId: UUID) -> (username: String, password: String)? {
        credentials[instanceId]
    }

    /// Credentials stored in the keychain for a server and auth type, used to prefill Settings.
    func storedCredentials(url: String, useApiClient: Bool) -> (username: String, password: String)? {
        guard !url.isEmpty else { return nil }
        let creds = Credentials().itemLookup(service: url.fqdn, useApiClient: useApiClient)
        return creds.count == 2 ? (creds[0], creds[1]) : nil
    }

    /// Verifies the credentials by requesting a token, then adds or updates the instance.
    /// Returns nil on success, otherwise a message describing the failure.
    func saveInstance(_ instance: JamfInstance, username: String, password: String) async -> String? {
        guard !instance.url.isEmpty, !username.isEmpty, !password.isEmpty else {
            return "Server URL, username, and password are required."
        }
        if instances.contains(where: { $0.id != instance.id && $0.url.fqdn == instance.url.fqdn && $0.useApiClient == instance.useApiClient }) {
            return "\(instance.url.fqdn) is already configured with this authentication type."
        }

        let token = await TokenManager.shared.requestToken(for: instance, username: username.lowercased(), password: password)
        guard token.authMessage == "success" else {
            await TokenManager.shared.invalidate(instance.id)
            return token.authMessage
        }

        let previous = instances.first(where: { $0.id == instance.id })
        if let index = instances.firstIndex(where: { $0.id == instance.id }) {
            instances[index] = instance
        } else {
            instances.append(instance)
        }
        JamfInstanceStore.save(instances)

        Credentials().save(service: instance.url.fqdn, account: username, data: password, useApiClient: instance.useApiClient)
        credentials[instance.id] = (username, password)
        if let previous, previous.url.fqdn != instance.url.fqdn || previous.useApiClient != instance.useApiClient {
            deleteCredentialsIfUnused(previous)
        }

        statuses[instance.id] = InstanceStatus(connection: .connected, authMessage: "success")
        writeToLog.message(stringOfText: ["[Auth] Settings saved — token granted for \(instance.url)"])

        Task { await refresh(instance) }
        return nil
    }

    func removeInstance(id: UUID) {
        guard let index = instances.firstIndex(where: { $0.id == id }) else { return }
        let removed = instances.remove(at: index)
        JamfInstanceStore.save(instances)
        statuses[id] = nil
        credentials[id] = nil
        fetchedExpiries[id] = nil
        expiryLastChecked[id] = nil
        expiryUnavailable[id] = nil
        if manualExpiries.contains(where: { $0.instanceId == id }) {
            manualExpiries.removeAll { $0.instanceId == id }
            ManualExpiryStore.save(manualExpiries)
        }
        deleteCredentialsIfUnused(removed)
        Task { await TokenManager.shared.invalidate(id) }
        updateMenuBarIcon()
        writeToLog.message(stringOfText: ["[Settings] Removed instance \(removed.url)"])
    }

    /// Keychain entries are keyed by server and auth type, so only delete when no other instance shares them.
    private func deleteCredentialsIfUnused(_ instance: JamfInstance) {
        let stillUsed = instances.contains { $0.url.fqdn == instance.url.fqdn && $0.useApiClient == instance.useApiClient }
        if !stillUsed {
            Credentials().delete(service: instance.url.fqdn, useApiClient: instance.useApiClient)
        }
    }

    // MARK: - LaunchAgent

    func applyLaunchAgent(_ enable: Bool) {
        if enable {
            guard !fm.fileExists(atPath: launchAgentPath) else { return }
            let dir = NSHomeDirectory() + "/Library/LaunchAgents"
            if !fm.fileExists(atPath: dir) {
                try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            }
            let src = Bundle.main.bundlePath + "/Contents/Resources/com.jamf.cloudmonitor.plist"
            try? fm.copyItem(atPath: src, toPath: launchAgentPath)
        } else {
            if fm.fileExists(atPath: launchAgentPath) {
                try? fm.removeItem(atPath: launchAgentPath)
            }
        }
    }
}
