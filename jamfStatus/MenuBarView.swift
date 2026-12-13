import SwiftUI

// Wrapper that injects openSettings from the environment on macOS 14+,
// falling back to sendAction on macOS 13. Needed because @Environment(\.openSettings)
// cannot be guarded with @available on a stored property.
@available(macOS 14.0, *)
private struct SettingsButton: View {
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Button("Settings…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
    }
}

struct MenuBarView: View {
    @EnvironmentObject var monitor: MonitorViewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ExpiryWatch.enabledKey) private var expiryWatchEnabled: Bool = true

    var body: some View {
        Button("About…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "about")
        }

        Divider()

        if #available(macOS 14.0, *) {
            SettingsButton()
        } else {
            Button("Settings…") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
            }
        }

        Button("Check for Updates…") {
            checkForUpdates()
        }

        Divider()

        Button("View Status Page") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "cloud-status")
        }

        Button("View Log") {
            showLogs()
        }

        Divider()

        Button("Health Status…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "health-status")
        }

        // Expiry Watch window. Each server's renewals are in a submenu beneath it (see expiryMenu)
        if expiryWatchEnabled {
            Button("Expiry Watch…") {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "expiry-watch")
            }

            // Reminders not tied to a server get their own submenu; each server's renewals are listed under it
            if let other = monitor.expirySections.first(where: { $0.id == "unassigned" }) {
                expiryMenu(title: "Other Reminders", items: other.items)
            }
        }

        if monitor.instances.contains(where: { !monitor.status(for: $0.id).notifications.isEmpty }) {
            Button("Notifications…") {
                NSApp.activate(ignoringOtherApps: true)
                monitor.showInstanceAlert()
            }
        }

        // Connection status light for each Jamf Pro instance; selecting one opens it in the browser.
        // Emoji are used because menu bar menus don't reliably render custom image icons.
        // The instance's notifications, if any, are listed directly beneath it.
        ForEach(monitor.instances) { instance in
            let status = monitor.status(for: instance.id)
            // Red when the instance can't be reached or has unacknowledged notifications
            let healthy = status.connection == .connected && !monitor.hasUnacknowledgedAlerts(instance)
            Button("\(healthy ? "🟢" : "🔴") \(instance.displayName)") {
                if let url = URL(string: instance.url) {
                    NSWorkspace.shared.open(url)
                }
            }
            .help(instance.url)

            if expiryWatchEnabled {
                let expiries = monitor.expiries(for: instance.id)
                if !expiries.isEmpty {
                    expiryMenu(title: "      Expiry Watch", items: expiries)
                }
            }

            if !status.notifications.isEmpty {
                Menu("      Notifications (\(status.notifications.count))") {
                    // Acknowledged notifications stay listed, marked green
                    ForEach(status.notifications) { note in
                        Button("\(monitor.isAcknowledged(note, instance: instance) ? "🟢" : "🔴") \(note.displayTitle)") {
                            NSApp.activate(ignoringOtherApps: true)
                            monitor.showInstanceAlert(for: instance.id)
                        }
                    }
                }
            }
        }

        Divider()

        Menu("Help") {
            Button("jamfStatus Help") {
                if let url = URL(string: "https://github.com/jamf/jamfStatus#readme") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("Report an Issue") {
                if let url = URL(string: "https://github.com/jamf/jamfStatus/issues") {
                    NSWorkspace.shared.open(url)
                }
            }
            Divider()
            Text("jamfStatus \(AppInfo.version) (\(AppInfo.build))")
            Text("Updated by Russell Collis")
        }

        Divider()

        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }

    /// Submenu of renewals grouped into the colour bands, most urgent first. The title's light
    /// shows the most urgent band: green until something is within 60 days, then yellow, etc.
    @ViewBuilder
    private func expiryMenu(title: String, items: [ExpiryItem]) -> some View {
        let worst = items.map(\.level).max() ?? .ok
        Menu("\(title.prefix { $0 == " " })\(worst.emoji) \(title.trimmingCharacters(in: .whitespaces)) (\(items.count))") {
            ForEach([ExpiryLevel.expired, .critical, .warning, .notice, .ok], id: \.rawValue) { level in
                let band = items.filter { $0.level == level }
                if !band.isEmpty {
                    Section("\(level.emoji) \(level.label)") {
                        ForEach(band) { item in
                            Button("\(item.countdownText) · \(item.category.title)"
                                   + (item.displayName == item.category.title ? "" : " (\(item.displayName))")) {
                                NSApp.activate(ignoringOtherApps: true)
                                openWindow(id: "expiry-watch")
                            }
                        }
                    }
                }
            }
        }
    }

    private func checkForUpdates() {
        let version = AppInfo.version
        VersionCheck().versionCheck { updateAvailable in
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText     = "Running jamfStatus: \(version)"
                alert.informativeText = updateAvailable
                    ? "A new version is available."
                    : "No updates are currently available."
                alert.alertStyle = .informational
                if updateAvailable {
                    alert.addButton(withTitle: "View")
                    alert.addButton(withTitle: "Ignore")
                } else {
                    alert.addButton(withTitle: "OK")
                }
                let response = alert.runModal()
                if response == .alertFirstButtonReturn && updateAvailable {
                    if let url = URL(string: "https://github.com/jamf/jamfStatus/releases") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private func showLogs() {
        let path = (Log.path ?? "") + Log.file
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }
}
