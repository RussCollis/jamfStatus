import SwiftUI

// MARK: - Shared pieces

/// Colour-coded countdown capsule, e.g. "23 days" on orange.
struct ExpiryChip: View {
    let item: ExpiryItem

    var body: some View {
        let level = item.level
        Text(item.countdownText)
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(level == .notice ? Color.black : Color.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(minWidth: 84)
            .background(Capsule().fill(level.color))
            .accessibilityLabel("\(item.countdownText), \(level.label)")
    }
}

/// Key to the colour bands.
struct ExpiryLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            ForEach([ExpiryLevel.ok, .notice, .warning, .critical, .expired], id: \.rawValue) { level in
                HStack(spacing: 4) {
                    Circle().fill(level.color).frame(width: 8, height: 8)
                    Text(legendText(level))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func legendText(_ level: ExpiryLevel) -> String {
        switch level {
        case .ok:       return "> \(ExpiryWatch.noticeDays)d"
        case .notice:   return "≤ \(ExpiryWatch.noticeDays)d"
        case .warning:  return "≤ \(ExpiryWatch.warningDays)d"
        case .critical: return "≤ \(ExpiryWatch.criticalDays)d"
        case .expired:  return "Expired"
        }
    }
}

// MARK: - Window

struct ExpiryWatchView: View {
    @EnvironmentObject var monitor: MonitorViewModel
    @AppStorage(ExpiryWatch.enabledKey) private var enabled: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 380)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Expiry Watch")
                    .font(.system(size: 15, weight: .semibold))
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ExpiryLegend()
            Button {
                monitor.refreshExpiriesNow()
            } label: {
                if monitor.isRefreshingExpiries {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .help("Read renewal dates from Jamf Pro now")
            .disabled(!enabled || monitor.isRefreshingExpiries)
        }
        .padding(12)
    }

    @ViewBuilder
    private var content: some View {
        let sections = monitor.expirySections
        if !enabled {
            placeholder("Expiry Watch is turned off. Turn it on in Settings › Expiry Watch.")
        } else if sections.isEmpty {
            placeholder(monitor.instances.isEmpty
                        ? "No Jamf Pro instances configured."
                        : "No renewal dates found yet. Add APNs and API client secret dates in Settings › Expiry Watch.")
        } else {
            List {
                ForEach(sections) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            row(item)
                        }
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func row(_ item: ExpiryItem) -> some View {
        HStack(spacing: 10) {
            ExpiryChip(item: item)
            Image(systemName: item.category.symbol)
                .frame(width: 20)
                .foregroundStyle(item.level.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.category.title)
                    .font(.system(size: 13, weight: .medium))
                if item.displayName != item.category.title {
                    Text(item.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(item.expires.formatted(date: .abbreviated, time: .omitted))
                    .font(.system(size: 12))
                    .monospacedDigit()
                Text(item.source.label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private var footer: some View {
        HStack {
            Text(lastCheckedText)
            Spacer()
            Text("Alerts at \(ExpiryWatch.noticeDays), \(ExpiryWatch.warningDays) and \(ExpiryWatch.criticalDays) days, then daily.")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
    }

    private var summary: String {
        let items = monitor.allExpiries
        guard let next = items.first else { return "Counts down to every renewal that can break the fleet" }
        let due = items.filter { $0.level >= .warning }.count
        let soonest = "Next: \(next.category.title) — \(next.countdownText)"
        return due == 0 ? soonest : "\(due) due within \(ExpiryWatch.warningDays) days · \(soonest)"
    }

    private var lastCheckedText: String {
        guard let last = monitor.expiryLastChecked.values.min() else { return "Not checked yet" }
        return "Last checked \(last.formatted(date: .omitted, time: .shortened))"
    }
}

// MARK: - Alert popup

struct ExpiryAlertView: View {
    let header: String
    let items: [ExpiryItem]
    let instanceName: (UUID?) -> String
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "calendar.badge.exclamationmark")
                    .font(.system(size: 28))
                    .foregroundStyle((items.map(\.level).max() ?? .notice).color)
                Text(header)
                    .font(.system(size: 15, weight: .semibold))
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    HStack(spacing: 10) {
                        ExpiryChip(item: item)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(instanceName(item.instanceId)): \(item.category.title)")
                                .font(.system(size: 12, weight: .medium))
                            Text(detail(item))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Text("Shown at 60, 30 and 7 days, then daily until renewed.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("OK", action: onDismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    private func detail(_ item: ExpiryItem) -> String {
        let date = item.expires.formatted(date: .long, time: .omitted)
        return item.displayName == item.category.title ? date : "\(item.displayName) · \(date)"
    }
}

final class ExpiryAlertPanel: NSPanel {

    init(header: String, items: [ExpiryItem], instanceName: @escaping (UUID?) -> String) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 200),
            styleMask:   [.titled, .closable, .nonactivatingPanel],
            backing:     .buffered,
            defer:       false
        )

        self.title                  = header
        self.level                  = .floating
        self.isFloatingPanel        = true
        self.hidesOnDeactivate      = false
        self.becomesKeyOnlyIfNeeded = true
        self.isReleasedWhenClosed   = false
        self.collectionBehavior     = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = ExpiryAlertView(header: header, items: items, instanceName: instanceName) { [weak self] in
            self?.orderOut(nil)
        }
        let hosting = NSHostingView(rootView: view)
        hosting.autoresizingMask = [.width, .height]
        self.contentView = hosting
        self.setContentSize(hosting.fittingSize)
    }

    func showOnActiveScreen() {
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            setFrameOrigin(NSPoint(x: frame.maxX - self.frame.width - 20,
                                   y: frame.maxY - self.frame.height - 20))
        }
        orderFrontRegardless()
    }
}
