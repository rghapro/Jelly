import SwiftUI

struct HostDiscoverySheetView: View {
    @ObservedObject var syncClient: JellySyncClient
    @ObservedObject var browser: BonjourHostBrowser
    @Environment(\.dismiss) private var dismiss

    @State private var manualHost: String = ""
    @State private var manualPortText: String = "8085"
    @State private var passcodeInput: String = ""
    @State private var selectedProtectedHost: DiscoveredPeanutButterHost? = nil

    var body: some View {
        let theme = syncClient.settings.stageTheme
        let rowBg = JellyTheme.modalCardBackground(theme: theme)
        return NavigationStack {
            List {
                switch syncClient.connectionState {
                case .connecting(let label):
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Connecting to \(label)...")
                                .font(.subheadline)
                            Spacer()
                            Button("Stop", role: .destructive) {
                                syncClient.disconnect(clearReconnect: true)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .listRowBackground(rowBg)
                case .error(let msg):
                    Section {
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
                    .listRowBackground(rowBg)
                default:
                    EmptyView()
                }

                if case .authRequired(_, _, let hostName) = syncClient.connectionState {
                    Section("Passcode Required for \(hostName)") {
                        SecureField("Enter Band / Charts Passcode", text: $passcodeInput)
                        Button("Unlock & Connect") {
                            syncClient.submitPasscode(passcodeInput)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(rowBg)
                } else if let protected = selectedProtectedHost {
                    Section("Passcode Required for \(protected.name)") {
                        SecureField("Enter Band / Charts Passcode", text: $passcodeInput)
                        HStack {
                            Button("Cancel", role: .cancel) {
                                selectedProtectedHost = nil
                                passcodeInput = ""
                            }
                            Spacer()
                            Button("Connect") {
                                syncClient.connect(toDiscovered: protected, passcode: passcodeInput)
                                selectedProtectedHost = nil
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .listRowBackground(rowBg)
                }

                Section {
                    if browser.hosts.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching for Host...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(browser.hosts) { host in
                            Button {
                                if host.requiresPasscode {
                                    selectedProtectedHost = host
                                } else {
                                    syncClient.connect(toDiscovered: host)
                                }
                            } label: {
                                HStack {
                                    Image(systemName: "desktopcomputer")
                                        .foregroundStyle(JellyTheme.pbBlue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(host.name)
                                            .font(.headline)
                                        if let ip = host.resolvedHost, let port = host.resolvedPort {
                                            Text("\(ip):\(String(port))")
                                                .font(.caption.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("Resolving address...")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if host.requiresPasscode {
                                        Image(systemName: "lock.fill")
                                            .foregroundStyle(JellyTheme.pbAmberText)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Discovered Hosts")
                        Spacer()
                        Button("Refresh") {
                            browser.restart()
                        }
                        .font(.caption)
                    }
                }
                .listRowBackground(rowBg)

                Section("Manual IP Connection") {
                    TextField("Host IP (e.g. 192.168.1.42)", text: $manualHost)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Port (default 8085)", text: $manualPortText)
                        .keyboardType(.numberPad)
                    SecureField("Optional Charts Passcode", text: $passcodeInput)
                    Button("Connect Manually") {
                        let port = UInt16(manualPortText) ?? 8085
                        syncClient.connect(
                            host: manualHost,
                            port: port,
                            passcode: passcodeInput.isEmpty ? nil : passcodeInput
                        )
                    }
                    .disabled(manualHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .listRowBackground(rowBg)

                if syncClient.connectionState.isConnected || syncClient.connectionState.isConnecting {
                    Section {
                        Button(syncClient.connectionState.isConnected ? "Disconnect" : "Stop Reconnecting", role: .destructive) {
                            syncClient.disconnect(clearReconnect: true)
                            dismiss()
                        }
                    }
                    .listRowBackground(rowBg)
                }
            }
            .scrollContentBackground(.hidden)
            .background(JellyTheme.modalBackground(theme: theme))
            .navigationTitle("Connect to PeanutButter")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                let last = OfflineChartStore.shared.loadLastManualConnection()
                if manualHost.isEmpty {
                    manualHost = last.host
                    manualPortText = "\(last.port)"
                }
            }
            .onChange(of: syncClient.connectionState) { _, newState in
                if newState.isConnected {
                    dismiss()
                }
            }
        }
        .tint(JellyTheme.pbBlue)
        .preferredColorScheme(theme.isDark ? .dark : .light)
    }
}
