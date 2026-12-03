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
        NavigationStack {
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
                case .error(let msg):
                    Section {
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }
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
                }

                Section {
                    if browser.hosts.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching for PeanutButter on stage Wi-Fi...")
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
                                        .foregroundStyle(.cyan)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(host.name)
                                            .font(.headline)
                                        Text("_peanutbutter._tcp • v\(host.protocolVersion)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if host.requiresPasscode {
                                        Image(systemName: "lock.fill")
                                            .foregroundStyle(.orange)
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

                if syncClient.connectionState.isConnected || syncClient.connectionState.isConnecting {
                    Section {
                        Button(syncClient.connectionState.isConnected ? "Disconnect" : "Stop Reconnecting", role: .destructive) {
                            syncClient.disconnect(clearReconnect: true)
                            dismiss()
                        }
                    }
                }
            }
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
    }
}
