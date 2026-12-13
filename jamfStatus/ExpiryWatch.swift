//
//  ExpiryWatch.swift
//
//  Expiry Watch: counts down to the renewals that can break the fleet (APNs certificate,
//  ABM/ADE and VPP tokens, the Jamf built-in CA, SSO and Cloud Identity Provider (LDAP)
//  certificates, and API client secrets), with colour-coded warnings at 60, 30 and 7 days.
//

import SwiftUI
import OSLog

// MARK: - Settings

enum ExpiryWatch {
    static let enabledKey     = "expiryWatchEnabled"
    static let affectsIconKey = "expiryWatchAffectsIcon"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var affectsIcon: Bool { UserDefaults.standard.object(forKey: affectsIconKey) as? Bool ?? true }

    /// How often renewal dates are read from each Jamf Pro server. They change rarely.
    static let refreshInterval: TimeInterval = 6 * 60 * 60

    /// Warning thresholds, in days.
    static let noticeDays   = 60
    static let warningDays  = 30
    static let criticalDays = 7
}

// MARK: - Category

enum ExpiryCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case apns, ade, vpp, builtInCA, sso, cloudLDAP, apiClient, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .apns:      return "APNs Push Certificate"
        case .ade:       return "ABM / ADE Token"
        case .vpp:       return "VPP Token"
        case .builtInCA: return "Jamf Built-in CA"
        case .sso:       return "SSO Certificate"
        case .cloudLDAP: return "LDAP / Cloud IdP Certificate"
        case .apiClient: return "API Client Secret"
        case .other:     return "Other"
        }
    }

    var symbol: String {
        switch self {
        case .apns:      return "bell.badge"
        case .ade:       return "building.2"
        case .vpp:       return "cart"
        case .builtInCA: return "checkmark.seal"
        case .sso:       return "person.badge.key"
        case .cloudLDAP: return "person.3"
        case .apiClient: return "key"
        case .other:     return "calendar"
        }
    }

    /// Categories Jamf Pro reports itself (through the API or its notifications).
    static let automatic: [ExpiryCategory] = [.apns, .ade, .vpp, .builtInCA, .sso, .cloudLDAP]

    var defaultsKey: String { "expiryWatch.\(rawValue)" }

    /// Whether this category is watched. Reminders entered by hand are always shown.
    var isEnabled: Bool {
        guard Self.automatic.contains(self) else { return true }
        return UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }
}

// MARK: - Level

/// Colour band for how close a renewal is.
enum ExpiryLevel: Int, Comparable, Sendable {
    case ok, notice, warning, critical, expired

    init(days: Int) {
        switch days {
        case ..<0:                          self = .expired
        case ...ExpiryWatch.criticalDays:   self = .critical
        case ...ExpiryWatch.warningDays:    self = .warning
        case ...ExpiryWatch.noticeDays:     self = .notice
        default:                            self = .ok
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var color: Color {
        switch self {
        case .ok:       return .green
        case .notice:   return .yellow
        case .warning:  return .orange
        case .critical: return .red
        case .expired:  return Color(red: 0.6, green: 0.0, blue: 0.0)
        }
    }

    /// Menus don't reliably show custom images, so they use emoji (as the instance lights do).
    var emoji: String {
        switch self {
        case .ok:       return "🟢"
        case .notice:   return "🟡"
        case .warning:  return "🟠"
        case .critical: return "🔴"
        case .expired:  return "⛔️"
        }
    }

    var label: String {
        switch self {
        case .ok:       return "More than \(ExpiryWatch.noticeDays) days"
        case .notice:   return "\(ExpiryWatch.noticeDays) days or less"
        case .warning:  return "\(ExpiryWatch.warningDays) days or less"
        case .critical: return "\(ExpiryWatch.criticalDays) days or less"
        case .expired:  return "Expired"
        }
    }
}

// MARK: - Item

struct ExpiryItem: Identifiable, Hashable, Sendable {
    enum Source: String, Sendable {
        case jamfPro, notification, manual

        var label: String {
            switch self {
            case .jamfPro:      return "From Jamf Pro"
            case .notification: return "From Jamf Pro notification"
            case .manual:       return "Entered manually"
            }
        }
    }

    let instanceId: UUID?
    let category: ExpiryCategory
    let name: String
    let expires: Date
    let source: Source
    var manualId: UUID?

    var id: String {
        "\(instanceId?.uuidString ?? "none")|\(category.rawValue)|\(manualId?.uuidString ?? name)"
    }

    /// Whole calendar days from today to the expiry day.
    func daysRemaining(from now: Date = Date()) -> Int {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: expires)).day ?? 0
    }

    var level: ExpiryLevel {
        expires < Date() ? .expired : ExpiryLevel(days: daysRemaining())
    }

    var countdownText: String {
        let days = daysRemaining()
        if expires < Date() {
            // Notifications don't say when something expired, only that it has
            return days < 0 && source != .notification ? "Expired \(-days)d ago" : "Expired"
        }
        switch days {
        case 0:  return "Today"
        case 1:  return "1 day"
        default: return "\(days) days"
        }
    }

    var displayName: String { name.isEmpty ? category.title : name }
}

// MARK: - Manual reminders

/// A renewal date entered by hand, for things Jamf Pro doesn't report (API client secrets,
/// or an exact APNs date before Jamf starts notifying).
struct ManualExpiry: Codable, Identifiable, Hashable {
    var id = UUID()
    var instanceId: UUID?
    var category: ExpiryCategory
    var name: String
    var expires: Date

    func item() -> ExpiryItem {
        ExpiryItem(instanceId: instanceId, category: category, name: name,
                   expires: expires, source: .manual, manualId: id)
    }
}

enum ManualExpiryStore {
    private static let key = "expiryWatchManual"

    static func load() -> [ManualExpiry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([ManualExpiry].self, from: data) else { return [] }
        return items
    }

    static func save(_ items: [ManualExpiry]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: - Section (for the Expiry Watch window)

struct ExpirySection: Identifiable {
    let id: String
    let title: String
    let items: [ExpiryItem]
}

// MARK: - Date parsing

/// Jamf Pro returns dates in several shapes: epoch seconds or milliseconds, ISO 8601 with or
/// without a time zone or fractional seconds, or a plain date.
enum ExpiryDateParser {
    private static let formats = [
        "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
        "yyyy-MM-dd'T'HH:mm:ssXXXXX",
        "yyyy-MM-dd'T'HH:mm:ss.SSSZ",
        "yyyy-MM-dd'T'HH:mm:ssZ",
        "yyyy-MM-dd'T'HH:mm:ss.SSS",
        "yyyy-MM-dd'T'HH:mm:ss",
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd",
        "yyyy/MM/dd",
        "EEE MMM dd HH:mm:ss zzz yyyy"
    ]

    static func parse(_ value: Any?) -> Date? {
        switch value {
        case let number as NSNumber:
            return fromEpoch(number.doubleValue)
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            if let number = Double(trimmed) { return fromEpoch(number) }
            let formatter = DateFormatter()
            formatter.locale   = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            for format in formats {
                formatter.dateFormat = format
                if let date = formatter.date(from: trimmed) { return date }
            }
            return nil
        default:
            return nil
        }
    }

    private static func fromEpoch(_ value: Double) -> Date? {
        guard value > 0 else { return nil }
        // Values this large are milliseconds
        return Date(timeIntervalSince1970: value > 100_000_000_000 ? value / 1000 : value)
    }
}

// MARK: - Fetcher

enum ExpiryFetchError: Error { case unauthorized }

/// Reads renewal dates from the Jamf Pro API. Each source is read on its own, so a missing
/// privilege for one (e.g. Read Volume Purchasing Locations) doesn't stop the others.
struct ExpiryFetcher {
    let instance: JamfInstance
    let token: String

    struct Result: Sendable {
        var items: [ExpiryItem] = []
        /// Categories that couldn't be read, so Jamf Pro notifications can stand in for them.
        var unavailable: Set<ExpiryCategory> = []
    }

    func fetch() async throws -> Result {
        var result = Result()
        for category in [ExpiryCategory.ade, .vpp, .builtInCA, .sso, .cloudLDAP] {
            if let items = try await fetch(category) {
                result.items += items
            } else {
                result.unavailable.insert(category)
            }
        }
        return result
    }

    /// Returns nil when the source couldn't be read.
    private func fetch(_ category: ExpiryCategory) async throws -> [ExpiryItem]? {
        switch category {
        case .ade:       return try await fetchADE()
        case .vpp:       return try await fetchVPP()
        case .builtInCA: return try await fetchBuiltInCA()
        case .sso:       return try await fetchSSO()
        case .cloudLDAP: return try await fetchCloudLDAP()
        default:         return nil
        }
    }

    private func item(_ category: ExpiryCategory, _ name: String, _ date: Date) -> ExpiryItem {
        ExpiryItem(instanceId: instance.id, category: category, name: name, expires: date, source: .jamfPro)
    }

    // Automated Device Enrollment (ABM/ASM) server tokens
    private func fetchADE() async throws -> [ExpiryItem]? {
        guard let rows = Self.rows(try await getJSON("v1/device-enrollments?page=0&page-size=200")) else { return nil }
        return rows.compactMap { row in
            guard let date = ExpiryDateParser.parse(row["tokenExpirationDate"]) else { return nil }
            return item(.ade, row["name"] as? String ?? "ADE instance", date)
        }
    }

    // Volume Purchasing (Apps and Books) location tokens
    private func fetchVPP() async throws -> [ExpiryItem]? {
        guard let rows = Self.rows(try await getJSON("v1/volume-purchasing-locations?page=0&page-size=200")) else { return nil }
        var items: [ExpiryItem] = []
        for row in rows {
            var date = Self.vppExpiry(row)
            // Some servers leave the expiry out of the list, so read the location itself
            if date == nil, let id = row["id"] {
                let detail = try await getJSON("v1/volume-purchasing-locations/\(id)") as? [String: Any]
                date = detail.flatMap(Self.vppExpiry)
            }
            guard let date else { continue }
            let name = row["name"] as? String ?? row["appleId"] as? String ?? "VPP location"
            items.append(item(.vpp, name, date))
        }
        return items
    }

    private static func vppExpiry(_ row: [String: Any]) -> Date? {
        ExpiryDateParser.parse(row["tokenExpiration"]) ?? ExpiryDateParser.parse(row["expirationDate"])
    }

    // Jamf Pro JSS Built-in Certificate Authority
    private func fetchBuiltInCA() async throws -> [ExpiryItem]? {
        guard let json = try await getJSON("v1/pki/certificate-authority/active") as? [String: Any] else { return nil }
        guard let date = ExpiryDateParser.parse(json["notAfter"]) else { return [] }
        return [item(.builtInCA, "JSS Built-in Certificate Authority", date)]
    }

    // SAML signing certificate. A null expiry means no certificate has been uploaded.
    private func fetchSSO() async throws -> [ExpiryItem]? {
        guard let json = try await getJSON("v2/sso/cert") as? [String: Any] else { return nil }
        let details = json["keystoreDetails"] as? [String: Any]
        guard let date = ExpiryDateParser.parse(details?["expiration"]) else { return [] }
        return [item(.sso, "SAML signing certificate", date)]
    }

    // Cloud Identity Provider (Secure LDAP) certificates
    private func fetchCloudLDAP() async throws -> [ExpiryItem]? {
        guard let rows = Self.rows(try await getJSON("v1/cloud-idp?page=0&page-size=100")) else { return nil }
        var items: [ExpiryItem] = []
        for row in rows {
            guard let id = row["id"] else { continue }
            let keystore = try await getJSON("v2/cloud-ldaps/\(id)/keystore") as? [String: Any]
            guard let date = ExpiryDateParser.parse(keystore?["expirationDate"]) else { continue }
            let name = row["displayName"] as? String ?? row["providerName"] as? String ?? "Cloud Identity Provider"
            items.append(item(.cloudLDAP, name, date))
        }
        return items
    }

    // MARK: Helpers

    /// Accepts either a bare array or a paged `{ "results": [...] }` response.
    private static func rows(_ json: Any?) -> [[String: Any]]? {
        if let array = json as? [[String: Any]] { return array }
        if let dict = json as? [String: Any], let results = dict["results"] as? [[String: Any]] { return results }
        return nil
    }

    /// Returns the decoded JSON, or nil when the request fails. Throws only on 401.
    private func getJSON(_ endpoint: String) async throws -> Any? {
        guard let url = URL(string: "\(instance.url)/api/\(endpoint)") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod  = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(AppInfo.userAgentHeader, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 401 { throw ExpiryFetchError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            Logger.jpapi.info("[\(instance.displayName, privacy: .public)] expiry request \(endpoint, privacy: .public) returned \(http.statusCode, privacy: .public)")
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data, options: .allowFragments)
    }
}

// MARK: - Notification fallback

extension ExpiryItem {
    /// Builds an item from a Jamf Pro expiry notification. Jamf only gives a day count, so the
    /// date is the end of that day. This is the only source for the APNs certificate, and stands
    /// in for other categories when the API can't be read (e.g. missing privileges).
    init?(notification note: ParsedNotification, instanceId: UUID) {
        let category: ExpiryCategory
        var expired = false
        switch note.type {
        case "PUSH_CERT_WILL_EXPIRE":                          category = .apns
        case "PUSH_CERT_EXPIRED":                              category = .apns;      expired = true
        case "DEP_INSTANCE_WILL_EXPIRE":                       category = .ade
        case "DEP_INSTANCE_EXPIRED":                           category = .ade;       expired = true
        case "VPP_ACCOUNT_WILL_EXPIRE":                        category = .vpp
        case "VPP_ACCOUNT_EXPIRED", "VPP_TOKEN_REVOKED":       category = .vpp;       expired = true
        case "SSO_CERT_WILL_EXPIRE":                           category = .sso
        case "SSO_CERT_EXPIRED":                               category = .sso;       expired = true
        case "CLOUD_LDAP_CERT_WILL_EXPIRE":                    category = .cloudLDAP
        case "CLOUD_LDAP_CERT_EXPIRED":                        category = .cloudLDAP; expired = true
        case "BUILT_IN_CA_EXPIRING":                           category = .builtInCA
        case "BUILT_IN_CA_EXPIRED":                            category = .builtInCA; expired = true
        default: return nil
        }

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let date: Date
        if expired {
            date = today.addingTimeInterval(-1)
        } else if let days = Int(note.params["days"] ?? note.params["validDays"] ?? "") {
            // End of the day it expires
            date = (cal.date(byAdding: .day, value: days + 1, to: today) ?? today).addingTimeInterval(-1)
        } else {
            return nil
        }

        self.init(instanceId: instanceId, category: category,
                  name: note.params["name"] ?? note.params["serverName"] ?? category.title,
                  expires: date, source: .notification)
    }
}
