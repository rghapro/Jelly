import SwiftUI
import UniformTypeIdentifiers

struct RootStageView: View {
    @ObservedObject var syncClient: JellySyncClient
    @ObservedObject var browser: BonjourHostBrowser

    @State private var isHostSheetPresented: Bool = false
    @State private var isFileImporterPresented: Bool = false
    @State private var importError: String? = nil

    var body: some View {
        NavigationSplitView {
            SetlistSidebarView(
                syncClient: syncClient,
                onOpenConnect: { isHostSheetPresented = true },
                onImportOffline: { isFileImporterPresented = true }
            )
        } detail: {
            ChartStageView(
                syncClient: syncClient,
                onOpenConnect: { isHostSheetPresented = true }
            )
        }
        .preferredColorScheme(syncClient.settings.darkStageTheme ? .dark : .light)
        .sheet(isPresented: $isHostSheetPresented) {
            HostDiscoverySheetView(syncClient: syncClient, browser: browser)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.json, .plainText, .text],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                do {
                    try syncClient.importOfflineFile(from: url)
                } catch {
                    importError = error.localizedDescription
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
        .alert("Import Failed", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .onAppear {
            updateBonjourScanning()
        }
        .onChange(of: syncClient.connectionState) { _, _ in
            updateBonjourScanning()
        }
        .onChange(of: isHostSheetPresented) { _, _ in
            updateBonjourScanning()
        }
    }

    private func updateBonjourScanning() {
        if isHostSheetPresented || !syncClient.connectionState.isConnected {
            browser.start()
        } else {
            browser.stop()
        }
    }
}
