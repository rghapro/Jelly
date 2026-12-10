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
        VStack(spacing: 0) {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if syncClient.isPracticeModeActive {
                if syncClient.isPracticeMixerOpen {
                    PracticeMixerDrawerView(
                        engine: syncClient.practiceEngine,
                        onHide: {
                            withAnimation(.easeInOut(duration: 0.20)) {
                                syncClient.isPracticeMixerOpen = false
                            }
                        }
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                PracticeTransportBarView(
                    syncClient: syncClient,
                    engine: syncClient.practiceEngine
                )
            }
        }
        .tint(JellyTheme.pbBlue)
        .preferredColorScheme(syncClient.settings.stageTheme.isDark ? .dark : .light)
        .sheet(isPresented: $isHostSheetPresented) {
            HostDiscoverySheetView(syncClient: syncClient, browser: browser)
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [
                UTType(filenameExtension: "jellypractice") ?? .zip,
                .zip,
                .json,
                .plainText,
                .text,
                .pdf,
                .xml,
                .data
            ],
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

/// Shared studio palette matching PeanutButter's matte hardware-inspired UI, with OLED Black and Light presets.
enum JellyTheme {
    static let pbBlue = Color(red: 0.251, green: 0.600, blue: 1.000)          // #4099FF
    static let pbAmber = Color(red: 1.000, green: 0.596, blue: 0.000)         // #FF9800
    static let pbAmberText = Color(red: 1.000, green: 0.718, blue: 0.302)     // #FFB74D
    static let pbGreen = Color(red: 0.204, green: 0.780, blue: 0.349)         // #34C759
    static let pbRed = Color(red: 0.980, green: 0.350, blue: 0.400)
    static let pbGoldChordDark = Color(red: 0.988, green: 0.780, blue: 0.278) // #FCC747
    static let pbGoldChordLight = Color(red: 0.761, green: 0.380, blue: 0.020)

    static func stageBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.078, green: 0.082, blue: 0.094)     // #141518
        case .oledBlack: return .black                                        // #000000
        case .light: return Color(red: 0.949, green: 0.953, blue: 0.965)
        }
    }

    static func headerBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.122, green: 0.125, blue: 0.141)     // #1F2024
        case .oledBlack: return Color(red: 0.031, green: 0.035, blue: 0.043)  // #08090B
        case .light: return Color(red: 0.980, green: 0.982, blue: 0.988)
        }
    }

    static func roadmapBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.102, green: 0.106, blue: 0.122)     // #1A1B1F
        case .oledBlack: return .black                                        // #000000
        case .light: return Color(red: 0.925, green: 0.930, blue: 0.945)
        }
    }

    static func sidebarBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.106, green: 0.110, blue: 0.125)     // #1B1C20
        case .oledBlack: return .black                                        // #000000
        case .light: return Color(red: 0.937, green: 0.941, blue: 0.953)
        }
    }

    static func cardBackground(theme: StageTheme, isActive: Bool) -> Color {
        switch theme {
        case .studio:
            return isActive
                ? Color(red: 0.133, green: 0.145, blue: 0.173)                // #22252C
                : Color(red: 0.118, green: 0.125, blue: 0.145)                // #1E2025
        case .oledBlack:
            return isActive
                ? Color(red: 0.059, green: 0.071, blue: 0.094)                // #0F1218
                : Color(red: 0.031, green: 0.035, blue: 0.043)                // #08090B
        case .light:
            return isActive ? Color.white : Color(red: 0.976, green: 0.980, blue: 0.988)
        }
    }

    static func cardHeaderBackground(theme: StageTheme, accent: Color, isActive: Bool) -> Color {
        if isActive {
            return accent.opacity(theme.isDark ? 0.16 : 0.12)
        }
        switch theme {
        case .studio: return Color(red: 0.145, green: 0.153, blue: 0.176)     // #25272D
        case .oledBlack: return Color(red: 0.059, green: 0.063, blue: 0.078)  // #0F1014
        case .light: return Color(red: 0.945, green: 0.949, blue: 0.961)
        }
    }

    static func controlFill(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.173, green: 0.180, blue: 0.200)     // #2C2E33
        case .oledBlack: return Color(red: 0.078, green: 0.082, blue: 0.098)  // #141519
        case .light: return Color(red: 0.910, green: 0.918, blue: 0.933)
        }
    }

    static func readoutFill(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.149, green: 0.157, blue: 0.176)     // #26282D
        case .oledBlack: return Color(red: 0.078, green: 0.082, blue: 0.098)  // #141519
        case .light: return Color(red: 0.925, green: 0.933, blue: 0.949)
        }
    }

    static func controlBorder(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.220, green: 0.231, blue: 0.251)     // #383A40
        case .oledBlack: return Color(red: 0.149, green: 0.157, blue: 0.188)  // #262830
        case .light: return Color.black.opacity(0.12)
        }
    }

    static func divider(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.188, green: 0.196, blue: 0.220)     // #303238
        case .oledBlack: return Color(red: 0.118, green: 0.125, blue: 0.149)  // #1E2026
        case .light: return Color.black.opacity(0.08)
        }
    }

    static func mutedText(theme: StageTheme) -> Color {
        theme.isDark ? Color(red: 0.494, green: 0.510, blue: 0.549) : Color.secondary // #7E828C
    }

    static func modalBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.106, green: 0.114, blue: 0.133)     // #1B1D22
        case .oledBlack: return Color(red: 0.051, green: 0.055, blue: 0.071)  // #0D0E12
        case .light: return Color(red: 0.949, green: 0.953, blue: 0.965)
        }
    }

    static func modalCardBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.149, green: 0.161, blue: 0.188)     // #262930
        case .oledBlack: return Color(red: 0.086, green: 0.094, blue: 0.122)  // #16181F
        case .light: return .white
        }
    }

    static func modalHeaderBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.129, green: 0.137, blue: 0.161)     // #212329
        case .oledBlack: return Color(red: 0.071, green: 0.078, blue: 0.102)  // #12141A
        case .light: return Color(red: 0.980, green: 0.982, blue: 0.988)
        }
    }

    static func modalSidebarBackground(theme: StageTheme) -> Color {
        switch theme {
        case .studio: return Color(red: 0.090, green: 0.098, blue: 0.118)     // #17191E
        case .oledBlack: return Color(red: 0.035, green: 0.039, blue: 0.051)  // #090A0D
        case .light: return Color(red: 0.918, green: 0.925, blue: 0.937)
        }
    }

    static func sectionProgressFillColor(
        theme: StageTheme,
        accent: Color,
        style: SectionProgressColorStyle,
        intensityPercent: Double
    ) -> Color {
        let alpha = max(0.0, min(1.0, intensityPercent / 100.0))
        switch style {
        case .neutral:
            if theme.isDark {
                return Color.white.opacity(alpha)
            } else {
                return Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(alpha)
            }
        case .sectionColor:
            return accent.opacity(alpha)
        }
    }
}
