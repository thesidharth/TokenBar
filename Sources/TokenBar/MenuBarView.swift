import AppKit
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: UsageStore
    @State private var showingSettings = false
    @State private var claudeCalibrateText = "8"
    @State private var antigravityCalibrateText = ""

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)

            Group {
                if showingSettings {
                    settingsContent
                } else {
                    limitsContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Divider().opacity(0.5)
            footerBar
        }
        .frame(width: 372, height: popoverHeight)
        .background(.regularMaterial)
    }

    private var popoverHeight: CGFloat {
        if showingSettings { return 460 }
        let count = store.visibleSnapshots.count
        if count == 0 { return 240 }
        if count == 1 { return 255 }
        if count == 2 { return 378 }
        return 468
    }

    // MARK: - Header & Footer

    private var headerBar: some View {
        HStack(spacing: 10) {
            // Trio mini logo stack in header (only visible AIs, or subtle gear if all hidden)
            if store.visibleSnapshots.isEmpty {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 24, height: 24)
                    Image(systemName: "eye.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: -5) {
                    ForEach(store.visibleSnapshots) { snap in
                        ProviderLogoView(provider: snap.provider, size: 14, showWhiteBacking: true)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(showingSettings ? "Settings" : "AI Limits")
                    .font(.system(size: 13.5, weight: .semibold))
                HStack(spacing: 5) {
                    Circle()
                        .fill(store.isRefreshing ? Color.orange : Color.green)
                        .frame(width: 6, height: 6)
                    Text(statusSubtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer()

            Button {
                Task { await store.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Refresh now")
            .disabled(store.isRefreshing)

            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    showingSettings.toggle()
                }
            } label: {
                Image(systemName: showingSettings ? "checkmark" : "gearshape")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(showingSettings ? Color.accentColor : Color.primary)
                    .frame(width: 26, height: 26)
                    .background(showingSettings ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(showingSettings ? "Done" : "Settings")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Quit")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var statusSubtitle: String {
        if store.isRefreshing { return "Checking limits…" }
        if let last = store.lastScannedAt {
            return "Updated \(UsageStore.formatRelative(last, from: store.now))"
        }
        return "Local · Read-only"
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(store.showRemainingPercent ? "Showing remaining %" : "Showing used %")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Button(store.showRemainingPercent ? "Show Used" : "Show Left") {
                store.showRemainingPercent.toggle()
            }
            .font(.system(size: 10, weight: .medium))
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: - Limits View (ONLY Limit + Refill Time)

    private var limitsContent: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 10) {
                if store.providerSnapshots.isEmpty {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading limits…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 56)
                } else if store.visibleSnapshots.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "eye.slash")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                        Text("All AI providers are hidden")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Turn them back on in Settings to see limits and timers.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Open Settings") {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showingSettings = true
                            }
                        }
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
                    .padding(.horizontal, 16)
                } else {
                    ForEach(store.visibleSnapshots) { snap in
                        ProviderLimitCard(
                            snapshot: snap,
                            showRemaining: store.showRemainingPercent,
                            now: store.now
                        )
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Settings View

    private var settingsContent: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 10) {
                settingsSection("Show / Hide AI Providers") {
                    Text("Hide any AI to remove it from both the top menu bar and the widget.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    ForEach(Provider.allCases) { p in
                        HStack(spacing: 8) {
                            ProviderLogoView(provider: p, size: 16)
                            Text(p.displayName)
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { store.isProviderVisible(p) },
                                set: { store.setProviderVisible(p, $0) }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                        }
                    }
                }

                settingsSection("Menu Bar Display") {
                    Picker("Style", selection: $store.menuBarModeRaw) {
                        ForEach(MenuBarMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode.rawValue)
                        }
                    }
                    .font(.system(size: 11.5))

                    Toggle("Show remaining % instead of used %", isOn: $store.showRemainingPercent)
                        .font(.system(size: 11.5))

                    Picker("Refresh interval", selection: Binding(
                        get: { store.refreshIntervalSeconds },
                        set: { store.refreshIntervalSeconds = $0; store.startTimers() }
                    )) {
                        Text("30 seconds").tag(30)
                        Text("1 minute").tag(60)
                        Text("5 minutes").tag(300)
                    }
                    .font(.system(size: 11.5))

                    Toggle("Launch at login", isOn: Binding(
                        get: { store.isLaunchAtLoginEnabled },
                        set: { store.setLaunchAtLogin($0) }
                    ))
                    .font(.system(size: 11.5))
                }

                settingsSection("Sync Refill Timers") {
                    Text("Manually set a countdown to match the web app if needed, or leave on Auto.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    ForEach(Provider.allCases) { p in
                        HStack(spacing: 6) {
                            ProviderLogoView(provider: p, size: 14)
                            Text(p.displayName)
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            Button("+1h") {
                                store.setManualReset(for: p, date: Date().addingTimeInterval(3600))
                            }
                            .controlSize(.mini)
                            Button("+3h") {
                                store.setManualReset(for: p, date: Date().addingTimeInterval(3 * 3600))
                            }
                            .controlSize(.mini)
                            Button("+5h") {
                                store.setManualReset(for: p, date: Date().addingTimeInterval(5 * 3600))
                            }
                            .controlSize(.mini)
                            Button("Auto") {
                                store.setManualReset(for: p, date: nil)
                            }
                            .controlSize(.mini)
                            .disabled(store.manualResetEpoch(for: p) == 0)
                        }
                    }
                }

                settingsSection("Estimated Limit Sensitivity") {
                    Text("ChatGPT reads live limits directly. For Claude & Antigravity, enter the exact Used % shown in their app to auto-calibrate.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)

                    calibrationRow(provider: .claude, text: $claudeCalibrateText)
                    calibrationRow(provider: .antigravity, text: $antigravityCalibrateText)

                    Divider().opacity(0.4)
                    budgetRow(label: "Claude 5h", value: $store.claude5hBudget, step: 50_000, range: 50_000...5_000_000)
                    budgetRow(label: "Claude 7d", value: $store.claude7dBudget, step: 250_000, range: 250_000...50_000_000)
                    Divider().opacity(0.4)
                    budgetRow(label: "Antigravity 5h", value: $store.antigravity5hBudget, step: 50_000, range: 50_000...10_000_000)
                    budgetRow(label: "Antigravity 7d", value: $store.antigravity7dBudget, step: 250_000, range: 250_000...50_000_000)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func settingsSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
            content()
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                )
        )
    }

    private func calibrationRow(provider: Provider, text: Binding<String>) -> some View {
        HStack(spacing: 6) {
            ProviderLogoView(provider: provider, size: 13, showWhiteBacking: true)
            Text(provider.displayName)
                .font(.system(size: 11, weight: .medium))
            Spacer()
            TextField("%", text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 10.5))
                .monospacedDigit()
                .frame(width: 40)
            Button("Sync 5h") {
                if let val = Double(text.wrappedValue.trimmingCharacters(in: .whitespaces)) {
                    store.calibrateBudget(provider: provider, isWeekly: false, actualUsedPercent: val)
                }
            }
            .controlSize(.mini)
            Button("Sync 7d") {
                if let val = Double(text.wrappedValue.trimmingCharacters(in: .whitespaces)) {
                    store.calibrateBudget(provider: provider, isWeekly: true, actualUsedPercent: val)
                }
            }
            .controlSize(.mini)
        }
    }

    private func budgetRow(label: String, value: Binding<Double>, step: Double, range: ClosedRange<Double>) -> some View {
        let level = Int((value.wrappedValue / 50_000).rounded())
        return HStack {
            Text(label)
                .font(.system(size: 11))
            Spacer()
            Text("Level \(level)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Stepper("", value: Binding(
                get: { value.wrappedValue },
                set: { value.wrappedValue = $0; store.recomputeSnapshots() }
            ), in: range, step: step)
            .labelsHidden()
            .controlSize(.small)
        }
    }
}

// MARK: - Provider Limit Card (Logo + Limit % + Refill Time ONLY)

struct ProviderLimitCard: View {
    let snapshot: ProviderSnapshot
    let showRemaining: Bool
    let now: Date

    private var p: Provider { snapshot.provider }

    private func barColor(for usedPercent: Double) -> Color {
        if usedPercent >= 95 { return Color(red: 0.90, green: 0.27, blue: 0.25) }
        if usedPercent >= 80 { return Color(red: 0.95, green: 0.62, blue: 0.12) }
        return p.accentColor
    }

    private func displayedPct(_ window: RateLimitWindow) -> Int {
        let v = showRemaining ? (100.0 - window.usedPercent) : window.usedPercent
        return Int(max(0, min(100, v)).rounded())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: Logo + Name + Badges + Big %
            HStack(spacing: 10) {
                ProviderLogoView(provider: p, size: 24, showWhiteBacking: true)
                    .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(p.displayName)
                        .font(.system(size: 13.5, weight: .semibold))
                    HStack(spacing: 5) {
                        if let plan = snapshot.planLabel, !plan.isEmpty {
                            pill(plan, color: p.accentColor)
                        }
                        pill(
                            snapshot.primaryWindow.sourceLabel,
                            color: snapshot.primaryWindow.sourceLabel == "Live"
                                ? .green
                                : (snapshot.primaryWindow.sourceLabel == "Manual" ? .orange : .secondary)
                        )
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(displayedPct(snapshot.primaryWindow))%")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(barColor(for: snapshot.primaryWindow.usedPercent))
                        .monospacedDigit()
                    Text(showRemaining ? "left (5h)" : "used (5h)")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            // 5-hour Limit & Refill Timer
            windowBar(
                label: "5h Limit",
                window: snapshot.primaryWindow,
                height: 8.5,
                prominent: true
            )

            // 7-day Limit & Reset Timer
            windowBar(
                label: "7d Limit",
                window: snapshot.secondaryWindow,
                height: 5.5,
                prominent: false
            )
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    snapshot.primaryWindow.usedPercent >= 90
                        ? barColor(for: snapshot.primaryWindow.usedPercent).opacity(0.45)
                        : Color.primary.opacity(0.07),
                    lineWidth: 1
                )
        )
    }

    private func windowBar(label: String, window: RateLimitWindow, height: CGFloat, prominent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: prominent ? 10.5 : 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text("\(displayedPct(window))%")
                    .font(.system(size: prominent ? 10.5 : 10, weight: .bold))
                    .foregroundStyle(barColor(for: window.usedPercent))
                    .monospacedDigit()

                Spacer()

                if let reset = window.resetsAt {
                    if reset <= now {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9.5))
                            Text("Refilled · Ready")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.green)
                    } else {
                        HStack(spacing: 3.5) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 9))
                            Text("Refills in \(UsageStore.formatCountdown(to: reset, from: now))")
                                .font(.system(size: prominent ? 10.5 : 10, weight: .medium))
                                .monospacedDigit()
                            Text("· \(UsageStore.formatClockTime(reset))")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                        .foregroundStyle(prominent ? Color.primary.opacity(0.8) : Color.secondary)
                    }
                } else {
                    Text("Ready · No active window")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            GeometryReader { geo in
                let barPct = showRemaining ? (100.0 - window.usedPercent) : window.usedPercent
                let fraction = min(1.0, max(0.0, barPct / 100.0))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(barColor(for: window.usedPercent))
                        .frame(width: max(fraction > 0 ? 5 : 0, geo.size.width * fraction))
                        .animation(.easeOut(duration: 0.35), value: fraction)
                }
            }
            .frame(height: height)
        }
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.16)))
            .foregroundStyle(color)
    }
}
