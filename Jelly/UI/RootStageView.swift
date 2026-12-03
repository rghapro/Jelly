import SwiftUI
import UniformTypeIdentifiers

struct RootStageView: View {
    @ObservedObject var syncClient: JellySyncClient
    @ObservedObject var browser: BonjourHostBrowser

    @State private var isHostSheetPresented: Bool = false
    @State private var isFileImporterPresented: Bool = false
    @State private var isCloudFolderPickerPresented: Bool = false
    @State private var importError: String? = nil

    var body: some View {
        NavigationSplitView {
            SetlistSidebarView(
                syncClient: syncClient,
                libraryStore: syncClient.libraryStore,
                cloudSync: syncClient.cloudSync,
                onOpenConnect: { isHostSheetPresented = true },
                onImportOffline: { isFileImporterPresented = true },
                onLinkCloudFolder: { isCloudFolderPickerPresented = true }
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
            allowedContentTypes: [.json, .plainText, .text, .pdf, .xml, .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                guard !urls.isEmpty else { return }
                do {
                    try syncClient.importFilesToLibrary(from: urls)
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
            if syncClient.cloudSync.isLinked {
                Task { await syncClient.cloudSync.syncNow() }
            }
        }
        .onOpenURL { url in
            do {
                try syncClient.importFilesToLibrary(from: [url])
            } catch {
                importError = error.localizedDescription
            }
        }
        .background(
            Color.clear
                .frame(width: 0, height: 0)
                .fileImporter(
                    isPresented: $isCloudFolderPickerPresented,
                    allowedContentTypes: [.folder],
                    allowsMultipleSelection: false
                ) { result in
                    switch result {
                    case .success(let urls):
                        guard let url = urls.first else { return }
                        syncClient.cloudSync.linkFolder(url: url)
                    case .failure(let error):
                        importError = error.localizedDescription
                    }
                }
        )
        .onChange(of: syncClient.connectionState) { _, _ in
            updateBonjourScanning()
        }
        .onChange(of: isHostSheetPresented) { _, _ in
            updateBonjourScanning()
        }
    }

    private func updateBonjourScanning() {
        if isHostSheetPresented {
            browser.start()
        } else {
            browser.stop()
        }
    }
}
