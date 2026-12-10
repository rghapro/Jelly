import SwiftUI
import PDFKit
import PencilKit
import JellyChartKit

private enum JellySettingsTab: String, CaseIterable, Identifiable {
    case chartAndDisplay = "Chart & Display"
    case liveSyncAndParts = "Live Sync & Parts"
    case storageAndAbout = "Storage & About"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .chartAndDisplay: return "music.note.list"
        case .liveSyncAndParts: return "antenna.radiowaves.left.and.right"
        case .storageAndAbout: return "internaldrive"
        }
    }
}

struct ChartStageView: View {
    @ObservedObject var syncClient: JellySyncClient
    let onOpenConnect: () -> Void

    @State private var isSettingsPopoverPresented: Bool = false
    @State private var isFullSettingsPresented: Bool = false
    @State private var isClearCacheConfirmPresented: Bool = false
    @State private var selectedSettingsTab: JellySettingsTab = .chartAndDisplay
    @State private var isEditingInk: Bool = false
    @State private var scrollProxyTarget: UUID? = nil
    @State private var targetedDropColumn: Int? = nil
    @State private var pagedSongIndex: Int? = nil

    private var song: ChartSetlistSongSummary? {
        syncClient.currentViewedSong
    }

    private var chart: SongChart? {
        syncClient.currentViewedChart
    }

    private var effectiveLiveKey: MusicalKey {
        let raw = syncClient.liveKey.isEmpty ? (song?.effectiveKey ?? chart?.baseKey ?? "C") : syncClient.liveKey
        return MusicalKey(parsing: raw) ?? MusicalKey(root: .c)
    }

    private var chartBaseKey: MusicalKey {
        MusicalKey(parsing: chart?.baseKey ?? song?.originalKey ?? "C") ?? effectiveLiveKey
    }

    private func navigateAdjacentSong(delta: Int) {
        let entries = visibleSongEntries
        guard let currentPos = entries.firstIndex(where: { $0.index == (pagedSongIndex ?? syncClient.viewedSongIndex) }) else {
            return
        }
        let nextPos = currentPos + delta
        guard entries.indices.contains(nextPos) else { return }
        let targetSongIndex = entries[nextPos].index
        withAnimation(.easeInOut(duration: 0.25)) {
            pagedSongIndex = targetSongIndex
        }
        syncClient.selectSong(at: targetSongIndex)
    }

    var body: some View {
        VStack(spacing: 0) {
            stageHeaderBar

            if syncClient.isShowingLookaheadForSkippedSong,
               syncClient.liveSongSummary?.skipInCharts != true {
                HStack(spacing: 8) {
                    Text("UP NEXT")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(JellyTheme.pbBlue)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Text("Now Playing: \(syncClient.liveSongSummary?.title ?? "Skipped Track") (Skipped)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(JellyTheme.pbBlue.opacity(0.22))
            }

            if !visibleSongEntries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(visibleSongEntries, id: \.index) { entry in
                            songStagePage(index: entry.index, pageSong: entry.song)
                                .containerRelativeFrame(.horizontal)
                                .id(entry.index)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $pagedSongIndex)
                .scrollDisabled(isEditingInk || (syncClient.settings.pdfScrollDirection == .horizontal && syncClient.currentViewedChart?.sourceFormat == .pdf))
                .onAppear {
                    pagedSongIndex = syncClient.viewedSongIndex
                }
                .onChange(of: syncClient.viewedSongIndex) { _, newIdx in
                    if pagedSongIndex != newIdx {
                        pagedSongIndex = newIdx
                    }
                }
                .onChange(of: syncClient.setlist?.setlistId) { _, _ in
                    pagedSongIndex = syncClient.viewedSongIndex
                }
                .onChange(of: syncClient.stageSource) { _, _ in
                    pagedSongIndex = syncClient.viewedSongIndex
                }
                .onChange(of: pagedSongIndex) { _, newIdx in
                    if let newIdx, newIdx != syncClient.viewedSongIndex {
                        syncClient.selectSong(at: newIdx)
                    }
                }
            } else {
                emptyStageView
            }
        }
        .background(JellyTheme.stageBackground(theme: syncClient.settings.stageTheme))
        .sheet(isPresented: $isFullSettingsPresented) {
            if #available(iOS 18.0, *) {
                fullSettingsSheet
                    .frame(minWidth: 680, idealWidth: 720, minHeight: 560, idealHeight: 620)
                    .presentationSizing(.fitted)
            } else {
                fullSettingsSheet
                    .frame(minWidth: 680, idealWidth: 720, minHeight: 560, idealHeight: 620)
            }
        }
        .confirmationDialog(
            "Clear Cached Live Charts?",
            isPresented: $isClearCacheConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("Clear Cached Charts", role: .destructive) {
                syncClient.clearLiveCache()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the last synced live setlist from this iPad. Your Library, Custom Sets, and Pencil notes are kept.")
        }
        .focusable()
        .onKeyPress(.downArrow) {
            advanceSong(by: 1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            advanceSong(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            advanceSong(by: -1)
            return .handled
        }
        .onKeyPress(.leftArrow) {
            advanceSong(by: -1)
            return .handled
        }
    }

    private var visibleSongEntries: [(index: Int, song: ChartSetlistSongSummary)] {
        guard let songs = syncClient.setlist?.songs else { return [] }
        return songs.enumerated().compactMap { idx, song in
            if !syncClient.isSongSkipped(song) || idx == syncClient.viewedSongIndex {
                return (index: idx, song: song)
            }
            return nil
        }
    }

    @ViewBuilder
    private func songStagePage(index: Int, pageSong: ChartSetlistSongSummary) -> some View {
        let isViewedPage = (index == syncClient.viewedSongIndex)
        let isLiveFollowedPage = (syncClient.isFollowingLive && index == syncClient.liveSongIndex && syncClient.stageSource == .live)
            || (isViewedPage && syncClient.isPracticeModeActive)
        let pageChart = syncClient.chart(for: pageSong)
        let rawLiveKey = (isViewedPage && !syncClient.liveKey.isEmpty)
            ? syncClient.liveKey
            : (pageSong.effectiveKey.isEmpty ? (pageChart?.baseKey ?? "C") : pageSong.effectiveKey)
        let pageLiveKey = MusicalKey(parsing: rawLiveKey) ?? MusicalKey(root: .c)
        let pageBaseKey = MusicalKey(parsing: pageChart?.baseKey ?? pageSong.originalKey) ?? pageLiveKey
        let pageDrawingKey = syncClient.drawingKey(for: pageSong)

        if let pageChart {
            let resolvedSections = SectionMapper.resolve(arrangementSections: pageSong.sections, chart: pageChart)
            let groupedSections = SectionMapper.groupConsecutive(resolvedSections)

            VStack(spacing: 0) {
                sectionPillsStrip(resolvedSections, isLiveActive: isLiveFollowedPage)

                if isLiveFollowedPage, let enqueuedName = syncClient.enqueuedSectionName {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.turn.down.right")
                        Text("NEXT: \(enqueuedName.uppercased())")
                            .font(.headline.weight(.black))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.orange)
                }

                if isLiveFollowedPage, let cue = syncClient.activeDirectionalCue {
                    HStack(spacing: 8) {
                        Image(systemName: "megaphone.fill")
                        Text(cue.uppercased())
                            .font(.title3.weight(.black))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(JellyTheme.pbBlue.opacity(0.88))
                }

                ZStack {
                    if pageChart.sourceFormat == .pdf, let pdfData = syncClient.pdfData(for: pageSong) {
                        PDFChartRepresentable(
                            songId: pageSong.songId,
                            drawingKey: pageDrawingKey,
                            pdfData: pdfData,
                            chart: pageChart,
                            resolvedSections: resolvedSections,
                            activeSectionId: isLiveFollowedPage ? syncClient.activeSectionId : nil,
                            manualScrollTarget: isViewedPage ? scrollProxyTarget : nil,
                            showAnnotations: syncClient.settings.showAnnotations,
                            isEditingInk: isEditingInk && isViewedPage,
                            invertColors: syncClient.settings.isPdfInverted(for: pageSong.songId),
                            scrollDirection: syncClient.settings.pdfScrollDirection,
                            onClearManualScroll: { scrollProxyTarget = nil },
                            onNavigateSong: { delta in navigateAdjacentSong(delta: delta) }
                        )
                    } else if pageChart.sourceFormat == .musicXml, let xmlData = syncClient.musicXmlData(for: pageSong) {
                        let pageCapo = syncClient.settings.effectiveCapo(for: pageSong.songId)
                        let rawDelta = pageBaseKey.semitones(to: pageLiveKey) - pageCapo
                        let normalizedDelta = ((rawDelta % 12) + 12) % 12
                        let signedDelta = normalizedDelta > 6 ? normalizedDelta - 12 : normalizedDelta
                        let zoom = min(1.6, max(0.65, syncClient.settings.fontSize / 18.0))
                        MusicXmlStageContainer(
                            clock: syncClient.transportClock,
                            chartKey: pageDrawingKey,
                            legacyFallbackSongId: pageSong.songId,
                            musicXmlData: xmlData,
                            chart: pageChart,
                            resolvedSections: resolvedSections,
                            transposeSemitones: signedDelta,
                            darkTheme: syncClient.settings.stageTheme.isDark,
                            zoomScale: zoom,
                            activeSectionId: isLiveFollowedPage ? syncClient.activeSectionId : nil,
                            manualScrollTarget: isViewedPage ? scrollProxyTarget : nil,
                            showAnnotations: syncClient.settings.showAnnotations,
                            isEditingInk: isEditingInk && isViewedPage,
                            onClearManualScroll: { scrollProxyTarget = nil }
                        )
                    } else {
                        structuredChartScrollView(
                            songId: pageSong.songId,
                            drawingKey: pageDrawingKey,
                            groupedSections: groupedSections,
                            baseKey: pageBaseKey,
                            targetKey: pageLiveKey,
                            capo: syncClient.settings.effectiveCapo(for: pageSong.songId),
                            notationMode: syncClient.settings.effectiveNotationMode(for: pageSong.songId),
                            showAnnotations: syncClient.settings.showAnnotations,
                            isEditingInk: isEditingInk && isViewedPage,
                            isLiveActive: isLiveFollowedPage,
                            isViewedPage: isViewedPage
                        )
                        .id(pageDrawingKey)
                    }
                }
            }
        } else {
            emptyStageView
        }
    }

    private func adjacentSongIndex(by delta: Int) -> Int? {
        guard let songs = syncClient.setlist?.songs, !songs.isEmpty, delta != 0 else { return nil }
        let step = delta > 0 ? 1 : -1
        var candidate = syncClient.viewedSongIndex + step
        while candidate >= 0 && candidate < songs.count {
            if !syncClient.isSongSkipped(songs[candidate]) {
                return candidate
            }
            candidate += step
        }
        return nil
    }

    private func advanceSong(by delta: Int) {
        if let target = adjacentSongIndex(by: delta) {
            syncClient.selectSong(at: target)
        }
    }

    // MARK: - Header Bar

    private var stageHeaderBar: some View {
        let theme = syncClient.settings.stageTheme
        let dark = theme.isDark
        return VStack(alignment: .leading, spacing: 8) {
            // Row 1: Title + Capped Chart Switcher + Hardware Controls (fixed 38pt height)
            HStack(spacing: 8) {
                Text(song?.title ?? "Jelly Charts")
                    .font(.system(size: 24, weight: .heavy))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                Spacer(minLength: 8)

                if let song, song.chartVariants.count > 1 {
                    Menu {
                        ForEach(song.chartVariants) { variant in
                            Button {
                                syncClient.selectVariant(variant, forSongId: song.songId)
                            } label: {
                                Label {
                                    Text(variantMenuLabel(for: variant))
                                } icon: {
                                    if syncClient.currentViewedVariant?.id == variant.id {
                                        Image(systemName: "checkmark")
                                    } else {
                                        Image(systemName: variantIconName(for: variant.sourceFormat))
                                    }
                                }
                            }
                        }

                        if shouldShowPreferredPartMenuActions {
                            Divider()
                            if let current = syncClient.currentViewedVariant,
                               !current.isDefault,
                               syncClient.settings.preferredPartName?.caseInsensitiveCompare(current.name) != .orderedSame {
                                Button {
                                    syncClient.setPreferredPart(current.name)
                                } label: {
                                    Label("Always Prefer \"\(current.name)\"", systemImage: "star")
                                }
                            }
                            if let pref = syncClient.settings.preferredPartName {
                                Button(role: .destructive) {
                                    syncClient.setPreferredPart(nil)
                                } label: {
                                    Label("Clear Preferred Part (\(pref))", systemImage: "star.slash")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: variantIconName(for: syncClient.currentViewedVariant?.sourceFormat ?? .structured))
                            Text(syncClient.currentViewedVariant?.name ?? "Chart")
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.bold))
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .frame(maxWidth: 200)
                        .background(JellyTheme.controlFill(theme: theme))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(JellyTheme.controlBorder(theme: theme), lineWidth: 1)
                        )
                    }
                }

                if let song, syncClient.currentViewedChart?.sourceFormat == .structured {
                    let activeNotation = syncClient.settings.effectiveNotationMode(for: song.songId)
                    let isNns = activeNotation == .nashvilleNumbers
                    Button {
                        let nextMode: ChordNotationMode = isNns ? .chords : .nashvilleNumbers
                        syncClient.settings.setNotationMode(nextMode, for: song.songId)
                    } label: {
                        Text(isNns ? "123" : "CHORDS")
                            .font(.subheadline.weight(.black))
                            .foregroundStyle(isNns ? JellyTheme.pbBlue : .primary)
                            .frame(width: 82)
                            .padding(.vertical, 7)
                            .background(isNns ? JellyTheme.pbBlue.opacity(0.18) : JellyTheme.controlFill(theme: theme))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(isNns ? JellyTheme.pbBlue.opacity(0.6) : JellyTheme.controlBorder(theme: theme), lineWidth: 1)
                            )
                    }
                    .help("Toggle Chords / Nashville Numbers for this song")
                }

                if song != nil {
                    Button {
                        isEditingInk.toggle()
                    } label: {
                        Image(systemName: isEditingInk ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                            .font(.body.weight(.bold))
                            .foregroundStyle(isEditingInk ? JellyTheme.pbAmberText : .primary)
                            .frame(width: 36, height: 34)
                            .background(isEditingInk ? JellyTheme.pbAmber.opacity(0.20) : JellyTheme.controlFill(theme: theme))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(isEditingInk ? JellyTheme.pbAmber.opacity(0.6) : JellyTheme.controlBorder(theme: theme), lineWidth: 1)
                            )
                    }
                    .help("Toggle Apple Pencil Annotations")
                }

                Button {
                    isSettingsPopoverPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.body.weight(.bold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 34)
                        .background(JellyTheme.controlFill(theme: theme))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(JellyTheme.controlBorder(theme: theme), lineWidth: 1)
                        )
                }
                .popover(isPresented: $isSettingsPopoverPresented) {
                    quickSettingsPopover
                }
            }
            .frame(height: 38)

            // Row 2: Hardware Readout Strip (fixed 34pt height)
            HStack(spacing: 10) {
                let defaultKey = song.flatMap { s -> String? in
                    let raw = s.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    return raw.isEmpty ? nil : (MusicalKey(parsing: raw)?.displayName ?? raw)
                } ?? ""
                let liveKeyNormalized: String = {
                    let raw = syncClient.liveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    return raw.isEmpty ? "" : (MusicalKey(parsing: raw)?.displayName ?? raw)
                }()
                let isKeyChanged = !defaultKey.isEmpty && !liveKeyNormalized.isEmpty && liveKeyNormalized != defaultKey
                HStack(spacing: 5) {
                    Text("KEY")
                        .font(.caption.weight(.black))
                        .foregroundStyle(isKeyChanged ? (dark ? JellyTheme.pbAmberText : JellyTheme.pbGoldChordLight) : JellyTheme.mutedText(theme: theme))
                    Text(formattedKeyReadout)
                        .font(.subheadline.weight(.black))
                        .foregroundStyle(isKeyChanged ? (dark ? JellyTheme.pbAmberText : JellyTheme.pbGoldChordLight) : JellyTheme.pbBlue)
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isKeyChanged ? JellyTheme.pbAmber.opacity(0.22) : JellyTheme.readoutFill(theme: theme))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isKeyChanged ? JellyTheme.pbAmber.opacity(0.65) : JellyTheme.controlBorder(theme: theme), lineWidth: isKeyChanged ? 1.5 : 1)
                )
                .animation(.easeInOut(duration: 0.15), value: isKeyChanged)

                if syncClient.liveBPM > 0 {
                    let defaultTS = song.map { "\(max(1, $0.timeSignatureNumerator))/\(max(1, $0.timeSignatureDenominator))" } ?? ""
                    let isTimeSigChanged = !defaultTS.isEmpty && !syncClient.liveTimeSignature.isEmpty && syncClient.liveTimeSignature != defaultTS
                    Text("\(JellySyncClient.formatBPM(syncClient.liveBPM)) BPM • \(syncClient.liveTimeSignature)")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .foregroundStyle(isTimeSigChanged ? (dark ? JellyTheme.pbAmberText : JellyTheme.pbGoldChordLight) : (dark ? Color(white: 0.78) : .secondary))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isTimeSigChanged ? JellyTheme.pbAmber.opacity(0.22) : JellyTheme.readoutFill(theme: theme))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isTimeSigChanged ? JellyTheme.pbAmber.opacity(0.65) : JellyTheme.controlBorder(theme: theme), lineWidth: isTimeSigChanged ? 1.5 : 1)
                        )
                        .animation(.easeInOut(duration: 0.15), value: isTimeSigChanged)
                }
                if !syncClient.isShowingLookaheadForSkippedSong {
                    TransportBeatBadge(
                        clock: syncClient.transportClock,
                        showBarBeatPill: syncClient.settings.showBarBeatPill,
                        showSectionBarPill: syncClient.settings.showSectionBarPill
                    )
                }
                if syncClient.isLoopActive {
                    Label(syncClient.loopMode == "infinite" ? "∞ LOOP" : "1X LOOP", systemImage: "repeat")
                        .font(.caption.weight(.black))
                        .foregroundStyle(JellyTheme.pbAmberText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(JellyTheme.pbAmber.opacity(0.18))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(JellyTheme.pbAmber.opacity(0.55), lineWidth: 1)
                        )
                }
                Spacer(minLength: 0)

                if let song, syncClient.currentViewedChart?.sourceFormat == .pdf {
                    let isInverted = syncClient.settings.isPdfInverted(for: song.songId)
                    Button {
                        syncClient.settings.setPdfInverted(!isInverted, for: song.songId)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "circle.lefthalf.filled")
                            Text("INVERT")
                        }
                        .font(.caption.weight(.black))
                        .foregroundStyle(isInverted ? JellyTheme.pbBlue : .primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isInverted ? JellyTheme.pbBlue.opacity(0.18) : JellyTheme.controlFill(theme: theme))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isInverted ? JellyTheme.pbBlue.opacity(0.6) : JellyTheme.controlBorder(theme: theme), lineWidth: 1)
                        )
                    }
                    .help("Invert PDF colors for this song")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 34)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(JellyTheme.headerBackground(theme: theme))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(JellyTheme.divider(theme: theme))
                .frame(height: 1)
        }
    }

    private var formattedKeyReadout: String {
        let activeCapo = syncClient.settings.effectiveCapo(for: song?.songId)
        if syncClient.settings.effectiveNotationMode(for: song?.songId) != .nashvilleNumbers,
           activeCapo > 0 {
            let shapeKey = effectiveLiveKey.transposed(bySemitones: -activeCapo)
            return "\(effectiveLiveKey.displayName) (Capo \(activeCapo) → \(shapeKey.displayName))"
        }
        return effectiveLiveKey.displayName
    }

    // MARK: - Section Pills Strip

    private func sectionPillsStrip(_ resolved: [ResolvedChartSection], isLiveActive: Bool = true) -> some View {
        let theme = syncClient.settings.stageTheme
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(resolved) { item in
                    let isActive = isLiveActive && syncClient.activeSectionId == item.arrangementSection.id
                    let isEnqueued = isLiveActive && syncClient.enqueuedSectionId == item.arrangementSection.id
                    let isNext = isLiveActive && syncClient.nextSectionId == item.arrangementSection.id
                    let pillColor = Color(hex: item.arrangementSection.colorHex) ?? .gray

                    Button {
                        scrollProxyTarget = item.arrangementSection.id
                        if syncClient.isPracticeModeActive {
                            syncClient.practiceEngine.jumpToSection(item.arrangementSection)
                        }
                    } label: {
                        Text(item.arrangementSection.abbreviation)
                            .font(.caption.weight(.black))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(pillColor.opacity(isActive ? 1.0 : 0.42))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(
                                        isEnqueued ? JellyTheme.pbAmber : (isActive ? Color.white : (isNext ? JellyTheme.pbBlue : Color.clear)),
                                        lineWidth: isEnqueued || isActive ? 2 : 1.5
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(JellyTheme.roadmapBackground(theme: theme))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(JellyTheme.divider(theme: theme))
                .frame(height: 1)
        }
    }

    // MARK: - Structured Chart Body

    private func splitIntoTwoColumns(
        _ groups: [GroupedChartSection],
        songId: UUID
    ) -> ([GroupedChartSection], [GroupedChartSection]) {
        guard groups.count > 1 else { return (groups, []) }
        let weights = groups.map { max(2, ($0.chartSection?.lines.count ?? 1) + 2) }
        let total = weights.reduce(0, +)
        var bestIdx = 1
        var bestDiff = Int.max
        var running = 0
        for idx in 1..<groups.count {
            running += weights[idx - 1]
            let diff = abs((total - running) - running)
            if diff < bestDiff {
                bestDiff = diff
                bestIdx = idx
            }
        }
        let overrides = syncClient.settings.columnOverridesBySongId[songId] ?? [:]
        if overrides.isEmpty {
            return (Array(groups[..<bestIdx]), Array(groups[bestIdx...]))
        }
        var left: [GroupedChartSection] = []
        var right: [GroupedChartSection] = []
        for (idx, group) in groups.enumerated() {
            let defaultCol = idx < bestIdx ? 0 : 1
            let col = overrides[group.id] ?? defaultCol
            if col == 0 {
                left.append(group)
            } else {
                right.append(group)
            }
        }
        return (left, right)
    }

    private func moveSectionCard(
        _ groupId: UUID,
        toColumn targetColumn: Int,
        songId: UUID,
        allGroups: [GroupedChartSection]
    ) {
        var overrides = syncClient.settings.columnOverridesBySongId[songId] ?? [:]
        if overrides.isEmpty {
            let (left, right) = splitIntoTwoColumns(allGroups, songId: songId)
            for g in left { overrides[g.id] = 0 }
            for g in right { overrides[g.id] = 1 }
        }
        overrides[groupId] = targetColumn
        withAnimation(.easeInOut(duration: 0.2)) {
            syncClient.settings.columnOverridesBySongId[songId] = overrides
        }
    }

    private func structuredChartScrollView(
        songId: UUID,
        drawingKey: String,
        groupedSections: [GroupedChartSection],
        baseKey: MusicalKey? = nil,
        targetKey: MusicalKey? = nil,
        capo: Int,
        notationMode: ChordNotationMode,
        showAnnotations: Bool,
        isEditingInk: Bool,
        isLiveActive: Bool = true,
        isViewedPage: Bool = true
    ) -> some View {
        GeometryReader { geo in
            let singleColCardWidth = max(0, geo.size.width - 40)
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if syncClient.settings.twoColumnLayout {
                            let (leftColumn, rightColumn) = splitIntoTwoColumns(groupedSections, songId: songId)
                            HStack(alignment: .top, spacing: 16) {
                                columnStack(
                                    groups: leftColumn,
                                    columnIndex: 0,
                                    songId: songId,
                                    allGroups: groupedSections,
                                    baseKey: baseKey,
                                    targetKey: targetKey,
                                    capo: capo,
                                    notationMode: notationMode,
                                    isLiveActive: isLiveActive
                                )
                                columnStack(
                                    groups: rightColumn,
                                    columnIndex: 1,
                                    songId: songId,
                                    allGroups: groupedSections,
                                    baseKey: baseKey,
                                    targetKey: targetKey,
                                    capo: capo,
                                    notationMode: notationMode,
                                    isLiveActive: isLiveActive
                                )
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(groupedSections) { group in
                                    sectionCard(
                                        group,
                                        baseKey: baseKey,
                                        targetKey: targetKey,
                                        capo: capo,
                                        notationMode: notationMode,
                                        isLiveActive: isLiveActive,
                                        singleColumnCardWidth: syncClient.settings.splitLongSectionsInSingleColumn ? singleColCardWidth : nil
                                    )
                                    .id(group.id)
                                }
                            }
                        }
                    }
                .padding(.horizontal, 20)
                .padding(.bottom, syncClient.isPracticeMixerOpen ? 220 : 40)
                .overlay {
                    if showAnnotations {
                        PencilAnnotationOverlay(
                            drawingKey: drawingKey,
                            legacyFallbackSongId: songId,
                            isEditingInk: isEditingInk
                        )
                        .allowsHitTesting(isEditingInk)
                    }
                }
            }
            .scrollDisabled(isEditingInk && !UIPencilInteraction.prefersPencilOnlyDrawing)
            .contentMargins(.vertical, 18, for: .scrollContent)
            .onAppear {
                if isLiveActive, (syncClient.isFollowingLive || syncClient.isPracticeModeActive), let activeId = syncClient.activeSectionId {
                    DispatchQueue.main.async {
                        scrollToSection(activeId, groupedSections: groupedSections, proxy: proxy, animated: false)
                    }
                }
            }
            .onChange(of: syncClient.activeSectionId) { _, newId in
                guard isLiveActive, (syncClient.isFollowingLive || syncClient.isPracticeModeActive), let newId else { return }
                scrollToSection(newId, groupedSections: groupedSections, proxy: proxy, animated: true)
            }
            .onChange(of: syncClient.isPracticeMixerOpen) { _, isOpen in
                guard isOpen, isLiveActive, syncClient.isPracticeModeActive, let activeId = syncClient.activeSectionId else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    scrollToSection(activeId, groupedSections: groupedSections, proxy: proxy, animated: true)
                }
            }
            .onChange(of: scrollProxyTarget) { _, target in
                guard isViewedPage, let target else { return }
                scrollToSection(target, groupedSections: groupedSections, proxy: proxy, animated: true)
                scrollProxyTarget = nil
            }
            }
        }
    }

    private func columnStack(
        groups: [GroupedChartSection],
        columnIndex: Int,
        songId: UUID,
        allGroups: [GroupedChartSection],
        baseKey: MusicalKey? = nil,
        targetKey: MusicalKey? = nil,
        capo: Int,
        notationMode: ChordNotationMode,
        isLiveActive: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(groups) { group in
                if isEditingInk {
                    sectionCard(group, baseKey: baseKey, targetKey: targetKey, capo: capo, notationMode: notationMode, isLiveActive: isLiveActive)
                        .id(group.id)
                } else {
                    sectionCard(group, baseKey: baseKey, targetKey: targetKey, capo: capo, notationMode: notationMode, isLiveActive: isLiveActive)
                        .id(group.id)
                        .draggable(group.id.uuidString)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(targetedDropColumn == columnIndex ? JellyTheme.pbBlue.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(
                    targetedDropColumn == columnIndex ? JellyTheme.pbBlue.opacity(0.75) : Color.clear,
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                )
        )
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let uuid = UUID(uuidString: raw) else {
                return false
            }
            moveSectionCard(uuid, toColumn: columnIndex, songId: songId, allGroups: allGroups)
            return true
        } isTargeted: { hovering in
            if hovering {
                targetedDropColumn = columnIndex
            } else if targetedDropColumn == columnIndex {
                targetedDropColumn = nil
            }
        }
    }

    private func scrollToSection(
        _ sectionId: UUID,
        groupedSections: [GroupedChartSection],
        proxy: ScrollViewProxy,
        animated: Bool
    ) {
        let targetGroupId = groupedSections.first(where: { $0.contains(arrangementSectionId: sectionId) })?.id ?? sectionId
        if animated {
            withAnimation(.easeOut(duration: 0.15)) {
                proxy.scrollTo(targetGroupId, anchor: .top)
            }
        } else {
            proxy.scrollTo(targetGroupId, anchor: .top)
        }
    }

    private func sectionCard(
        _ group: GroupedChartSection,
        baseKey: MusicalKey? = nil,
        targetKey: MusicalKey? = nil,
        capo: Int,
        notationMode: ChordNotationMode,
        isLiveActive: Bool = true,
        singleColumnCardWidth: CGFloat? = nil
    ) -> some View {
        let theme = syncClient.settings.stageTheme
        let isActive = isLiveActive && group.contains(arrangementSectionId: syncClient.activeSectionId)
        let isEnqueued = isLiveActive && group.contains(arrangementSectionId: syncClient.enqueuedSectionId)
        let accent = Color(hex: group.primaryArrangementSection.colorHex) ?? JellyTheme.pbBlue

        return VStack(alignment: .leading, spacing: 0) {
            // Card Header Bar (PeanutButter studio style)
            HStack(spacing: 8) {
                Text(group.primaryArrangementSection.name.uppercased())
                    .font(.system(size: max(12, syncClient.settings.fontSize * 0.68), weight: .black))
                    .tracking(0.6)
                    .foregroundStyle(accent)
                if let sliceLabel = group.sliceLabel {
                    Text(sliceLabel)
                        .font(.caption2.weight(.black))
                        .foregroundStyle(JellyTheme.pbAmberText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(JellyTheme.pbAmber.opacity(0.18))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(JellyTheme.pbAmber.opacity(0.5), lineWidth: 1)
                        )
                }
                if group.spanCount > 1 {
                    if isActive, let partIdx = group.activePartIndex(for: syncClient.activeSectionId) {
                        Text("\(partIdx + 1) / \(group.spanCount)")
                            .font(.caption2.weight(.black).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Text("×\(group.spanCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(JellyTheme.controlFill(theme: theme))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
                if isEnqueued {
                    Text("QUEUED")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(JellyTheme.pbAmber)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(JellyTheme.cardHeaderBackground(theme: theme, accent: accent, isActive: isActive))
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isActive ? accent.opacity(0.35) : JellyTheme.divider(theme: theme))
                    .frame(height: 1)
            }

            Group {
                if let chartSection = group.chartSection {
                    if let (leftLines, rightLines) = splitLinesForWideCard(
                        chartSection.lines,
                        cardWidth: singleColumnCardWidth,
                        fontSize: syncClient.settings.fontSize
                    ) {
                        HStack(alignment: .top, spacing: 24) {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(leftLines) { line in
                                    chartLineView(line, baseKey: baseKey, targetKey: targetKey, capo: capo, notationMode: notationMode)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(rightLines) { line in
                                    chartLineView(line, baseKey: baseKey, targetKey: targetKey, capo: capo, notationMode: notationMode)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(chartSection.lines) { line in
                                chartLineView(line, baseKey: baseKey, targetKey: targetKey, capo: capo, notationMode: notationMode)
                            }
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("—")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isActive && syncClient.settings.showSectionProgressFill {
                    SectionProgressFillBackground(
                        clock: syncClient.transportClock,
                        fillColor: JellyTheme.sectionProgressFillColor(
                            theme: theme,
                            accent: accent,
                            style: syncClient.settings.sectionProgressColorStyle,
                            intensityPercent: syncClient.settings.sectionProgressFillIntensity
                        )
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(JellyTheme.cardBackground(theme: theme, isActive: isActive))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(
                    isEnqueued ? JellyTheme.pbAmber : (isActive ? accent : JellyTheme.divider(theme: theme)),
                    lineWidth: isEnqueued || isActive ? 2 : 1
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture {
            guard syncClient.isPracticeModeActive && !isEditingInk else { return }
            scrollProxyTarget = group.primaryArrangementSection.id
            syncClient.practiceEngine.jumpToSection(group.primaryArrangementSection)
        }
    }

    private func splitLinesForWideCard(
        _ lines: [ChartLine],
        cardWidth: CGFloat?,
        fontSize: CGFloat
    ) -> ([ChartLine], [ChartLine])? {
        guard let cardWidth, cardWidth >= 540 else { return nil }
        let nonEmptyCount = lines.filter { $0.kind != .empty }.count
        guard nonEmptyCount >= 5 else { return nil }

        let halfColWidth = Double(cardWidth - 28.0 - 24.0) / 2.0
        for line in lines {
            let lyricLen = line.plainLyrics.count
            let chordLen = line.segments.compactMap(\.chord).joined(separator: "  ").count
            let estimatedWidth = Double(max(lyricLen, chordLen)) * Double(fontSize) * 0.58 + 16.0
            if estimatedWidth > halfColWidth {
                return nil
            }
        }

        var splitIndex = (lines.count + 1) / 2
        while splitIndex < lines.count && lines[splitIndex].kind == .empty {
            splitIndex += 1
        }
        guard splitIndex > 0, splitIndex < lines.count else { return nil }
        return (Array(lines[..<splitIndex]), Array(lines[splitIndex...]))
    }

    @ViewBuilder
    private func chartLineView(
        _ line: ChartLine,
        baseKey: MusicalKey? = nil,
        targetKey: MusicalKey? = nil,
        capo: Int,
        notationMode: ChordNotationMode
    ) -> some View {
        let fontSize = syncClient.settings.fontSize
        let chordColor = syncClient.settings.stageTheme.isDark ? JellyTheme.pbGoldChordDark : JellyTheme.pbGoldChordLight
        let resolvedBaseKey = baseKey ?? chartBaseKey
        let resolvedTargetKey = targetKey ?? effectiveLiveKey

        switch line.kind {
        case .empty:
            Spacer().frame(height: fontSize * 0.4)
        case .comment:
            if syncClient.settings.displayMode != .chordsOnly {
                Text(line.plainLyrics)
                    .font(.system(size: fontSize * 0.85).italic())
                    .foregroundStyle(.secondary)
            }
        case .lyricsOnly:
            if syncClient.settings.displayMode != .chordsOnly {
                Text(line.plainLyrics)
                    .font(.system(size: fontSize))
            }
        case .chordsOnly, .lyricAndChords:
            if syncClient.settings.displayMode == .lyricsOnly {
                if line.kind == .lyricAndChords {
                    Text(line.plainLyrics)
                        .font(.system(size: fontSize))
                }
            } else {
                WrappingChordLineView(
                    segments: line.segments,
                    showLyrics: syncClient.settings.displayMode == .chordsAndLyrics && line.kind == .lyricAndChords,
                    fontSize: fontSize,
                    chordColor: chordColor,
                    formatChord: { raw in
                        ChordFormatter.formatTokenParts(
                            raw,
                            fromKey: resolvedBaseKey,
                            toKey: resolvedTargetKey,
                            capo: capo,
                            notation: notationMode,
                            accidentalPreference: syncClient.settings.accidentalPreference
                        )
                    }
                )
            }
        }
    }

    // MARK: - Quick Settings Popover & Full Settings Sheet

    private var quickSettingsPopover: some View {
        let theme = syncClient.settings.stageTheme
        let rowBg = JellyTheme.modalCardBackground(theme: theme)
        let hasPdfInvertRow = song?.songId != nil && syncClient.currentViewedChart?.sourceFormat == .pdf
        return Form {
            Section("Quick Settings") {
                if let songId = song?.songId {
                    let currentCapo = syncClient.settings.effectiveCapo(for: songId)
                    Stepper(value: Binding(
                        get: { currentCapo },
                        set: { syncClient.settings.setCapo($0, for: songId) }
                    ), in: 0...7) {
                        Text("Capo: \(currentCapo)")
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Text Size")
                        Spacer()
                        Text("\(Int(syncClient.settings.fontSize)) pt")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ResettableSlider(
                        value: $syncClient.settings.fontSize,
                        defaultValue: 18.0,
                        range: 13...30
                    )
                    .frame(height: 36)
                }

                Picker("Display", selection: $syncClient.settings.displayMode) {
                    Text("Chords + Lyrics").tag(ChartDisplayMode.chordsAndLyrics)
                    Text("Chords Only").tag(ChartDisplayMode.chordsOnly)
                    Text("Lyrics Only").tag(ChartDisplayMode.lyricsOnly)
                }

                Picker("Theme", selection: Binding(
                    get: { syncClient.settings.stageTheme },
                    set: { newTheme in
                        syncClient.settings.stageTheme = newTheme
                        syncClient.settings.darkStageTheme = newTheme.isDark
                    }
                )) {
                    ForEach(StageTheme.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Toggle("2-Column Layout", isOn: $syncClient.settings.twoColumnLayout)
                Toggle("2-Column Long Sections", isOn: $syncClient.settings.splitLongSectionsInSingleColumn)
                    .disabled(syncClient.settings.twoColumnLayout)
                Toggle("Show Pencil Notes", isOn: $syncClient.settings.showAnnotations)
                if let songId = song?.songId, syncClient.currentViewedChart?.sourceFormat == .pdf {
                    Toggle("Invert PDF Colors", isOn: Binding(
                        get: { syncClient.settings.isPdfInverted(for: songId) },
                        set: { syncClient.settings.setPdfInverted($0, for: songId) }
                    ))
                }

                Button {
                    isSettingsPopoverPresented = false
                    DispatchQueue.main.async {
                        isFullSettingsPresented = true
                    }
                } label: {
                    HStack {
                        Label("Settings...", systemImage: "gearshape.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(JellyTheme.pbBlue)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listRowBackground(rowBg)
        }
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        .contentMargins(.top, 12, for: .scrollContent)
        .background(JellyTheme.modalBackground(theme: theme))
        .frame(width: 320, height: hasPdfInvertRow ? 595 : 535)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .tint(JellyTheme.pbBlue)
    }

    private var fullSettingsSheet: some View {
        let theme = syncClient.settings.stageTheme
        return VStack(spacing: 0) {
            // Header
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(JellyTheme.pbBlue)
                    Text("Settings")
                        .font(.headline.weight(.bold))
                }
                Spacer()
                Button("Done") {
                    isFullSettingsPresented = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(JellyTheme.modalHeaderBackground(theme: theme))

            Rectangle()
                .fill(JellyTheme.divider(theme: theme))
                .frame(height: 1)

            // Sidebar + Detail Pane
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(JellySettingsTab.allCases) { tab in
                        let isSelected = selectedSettingsTab == tab
                        Button {
                            selectedSettingsTab = tab
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: tab.icon)
                                    .font(.subheadline)
                                    .frame(width: 18)
                                Text(tab.rawValue)
                                    .font(.subheadline.weight(isSelected ? .bold : .medium))
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                            .background(isSelected ? JellyTheme.pbBlue : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(12)
                .frame(width: 204)
                .background(JellyTheme.modalSidebarBackground(theme: theme))

                Rectangle()
                    .fill(JellyTheme.divider(theme: theme))
                    .frame(width: 1)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 18) {
                        switch selectedSettingsTab {
                        case .chartAndDisplay:
                            chartAndDisplayTab(theme: theme)
                        case .liveSyncAndParts:
                            liveSyncAndPartsTab(theme: theme)
                        case .storageAndAbout:
                            storageAndAboutTab(theme: theme)
                        }
                    }
                    .padding(20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(JellyTheme.modalBackground(theme: theme))
            }
        }
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .tint(JellyTheme.pbBlue)
    }

    @ViewBuilder
    private func settingsCard<Content: View>(title: String, theme: StageTheme, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title.uppercased())
                .font(.caption2.weight(.black))
                .foregroundStyle(JellyTheme.mutedText(theme: theme))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(JellyTheme.modalCardBackground(theme: theme))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(JellyTheme.controlBorder(theme: theme), lineWidth: 1))
    }

    private func chartAndDisplayTab(theme: StageTheme) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: "Notation & Capo", theme: theme) {
                if let songId = song?.songId {
                    HStack {
                        Text("This Song")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if syncClient.settings.notationModeOverridesBySongId[songId] != nil {
                            Button("Reset") {
                                syncClient.settings.notationModeOverridesBySongId.removeValue(forKey: songId)
                            }
                            .font(.caption)
                        }
                    }
                    Picker("This Song Notation", selection: Binding(
                        get: { syncClient.settings.effectiveNotationMode(for: songId) },
                        set: { syncClient.settings.setNotationMode($0, for: songId) }
                    )) {
                        Text("Chords").tag(ChordNotationMode.chords)
                        Text("Numbers").tag(ChordNotationMode.nashvilleNumbers)
                    }
                    .pickerStyle(.segmented)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Default (All Songs)")
                        .font(.subheadline.weight(.semibold))
                    Picker("Default (All Songs)", selection: $syncClient.settings.notationMode) {
                        Text("Chords").tag(ChordNotationMode.chords)
                        Text("Numbers").tag(ChordNotationMode.nashvilleNumbers)
                    }
                    .pickerStyle(.segmented)
                }

                if let songId = song?.songId {
                    let currentCapo = syncClient.settings.effectiveCapo(for: songId)
                    Stepper(value: Binding(
                        get: { currentCapo },
                        set: { syncClient.settings.setCapo($0, for: songId) }
                    ), in: 0...7) {
                        Text("Capo (This Song): \(currentCapo)")
                            .font(.subheadline.weight(.semibold))
                    }
                }

                HStack {
                    Text("Accidentals")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("Accidentals", selection: $syncClient.settings.accidentalPreference) {
                        Text("Auto").tag(AccidentalPreference.auto)
                        Text("Flats (b)").tag(AccidentalPreference.flats)
                        Text("Sharps (#)").tag(AccidentalPreference.sharps)
                    }
                }
            }

            settingsCard(title: "Layout, Theme & Pencil", theme: theme) {
                HStack {
                    Text("Display")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("Display", selection: $syncClient.settings.displayMode) {
                        Text("Chords + Lyrics").tag(ChartDisplayMode.chordsAndLyrics)
                        Text("Chords Only").tag(ChartDisplayMode.chordsOnly)
                        Text("Lyrics Only").tag(ChartDisplayMode.lyricsOnly)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Text Size (double-tap to reset)")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(Int(syncClient.settings.fontSize)) pt")
                            .font(.subheadline.monospacedDigit().weight(.bold))
                            .foregroundStyle(JellyTheme.pbBlue)
                    }
                    ResettableSlider(
                        value: $syncClient.settings.fontSize,
                        defaultValue: 18.0,
                        range: 13...30
                    )
                    .frame(height: 36)
                }

                Toggle("2-Column Layout", isOn: $syncClient.settings.twoColumnLayout)
                    .font(.subheadline.weight(.semibold))
                Toggle("2-Column Long Sections", isOn: $syncClient.settings.splitLongSectionsInSingleColumn)
                    .font(.subheadline.weight(.semibold))
                    .disabled(syncClient.settings.twoColumnLayout)
                if syncClient.settings.twoColumnLayout,
                   let songId = song?.songId,
                   syncClient.settings.columnOverridesBySongId[songId] != nil {
                    Button("Reset Column Layout", role: .destructive) {
                        syncClient.settings.columnOverridesBySongId.removeValue(forKey: songId)
                    }
                    .font(.subheadline)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Theme")
                        .font(.subheadline.weight(.semibold))
                    Picker("Theme", selection: Binding(
                        get: { syncClient.settings.stageTheme },
                        set: { newTheme in
                            syncClient.settings.stageTheme = newTheme
                            syncClient.settings.darkStageTheme = newTheme.isDark
                        }
                    )) {
                        ForEach(StageTheme.allCases, id: \.self) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Toggle("Show Pencil Notes", isOn: $syncClient.settings.showAnnotations)
                    .font(.subheadline.weight(.semibold))
                if let songId = song?.songId, syncClient.currentViewedChart?.sourceFormat == .pdf {
                    Toggle("Invert PDF Colors", isOn: Binding(
                        get: { syncClient.settings.isPdfInverted(for: songId) },
                        set: { syncClient.settings.setPdfInverted($0, for: songId) }
                    ))
                    .font(.subheadline.weight(.semibold))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("PDF Scrolling")
                        .font(.subheadline.weight(.semibold))
                    Picker("PDF Scrolling", selection: $syncClient.settings.pdfScrollDirection) {
                        ForEach(PdfScrollDirection.allCases, id: \.self) { dir in
                            Text(dir.displayName).tag(dir)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Text("Apple Pencil drawing follows iPadOS Settings → Apple Pencil (“Only Draw with Apple Pencil”).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            settingsCard(title: "Section & Song Progress", theme: theme) {
                Toggle("Bar & Beat Counter", isOn: $syncClient.settings.showBarBeatPill)
                    .font(.subheadline.weight(.semibold))
                Toggle("Section Bar Count", isOn: $syncClient.settings.showSectionBarPill)
                    .font(.subheadline.weight(.semibold))
                Toggle("Section Progress Fill", isOn: $syncClient.settings.showSectionProgressFill)
                    .font(.subheadline.weight(.semibold))

                if syncClient.settings.showSectionProgressFill {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Fill Color")
                            .font(.subheadline.weight(.semibold))
                        Picker("Fill Color", selection: $syncClient.settings.sectionProgressColorStyle) {
                            ForEach(SectionProgressColorStyle.allCases, id: \.self) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Fill Intensity (double-tap to reset)")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(Int(syncClient.settings.sectionProgressFillIntensity))%")
                                .font(.subheadline.monospacedDigit().weight(.bold))
                                .foregroundStyle(JellyTheme.pbBlue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(JellyTheme.pbBlue.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    syncClient.settings.sectionProgressFillIntensity = 8.0
                                }
                        }
                        ResettableSlider(
                            value: $syncClient.settings.sectionProgressFillIntensity,
                            defaultValue: 8.0,
                            range: 2...25
                        )
                        .frame(height: 36)
                    }
                }
            }
        }
    }

    private func liveSyncAndPartsTab(theme: StageTheme) -> some View {
        settingsCard(title: "Live Sync & Instrument Parts", theme: theme) {
            Toggle("Skip Songs Without Charts", isOn: $syncClient.settings.skipSongsWithoutCharts)
                .font(.subheadline.weight(.semibold))
            Toggle("Auto-Save Synced Charts", isOn: $syncClient.settings.autoSaveSyncedChartsToLibrary)
                .font(.subheadline.weight(.semibold))

            HStack {
                Text("Preferred Part")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Menu {
                    Button {
                        syncClient.setPreferredPart(nil)
                    } label: {
                        HStack {
                            Text("Chord Chart (Default)")
                            if syncClient.settings.preferredPartName == nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    let setlistParts = syncClient.availableSetlistPartNames
                    if !setlistParts.isEmpty {
                        Section("In This Setlist") {
                            ForEach(setlistParts, id: \.self) { name in
                                preferredPartMenuButton(name)
                            }
                        }
                    }

                    Divider()

                    Menu("Strings") {
                        ForEach(["Violin 1", "Violin 2", "Viola", "Cello", "Upright Bass", "Strings"], id: \.self) { name in
                            preferredPartMenuButton(name)
                        }
                    }
                    Menu("Brass") {
                        ForEach(["Trumpet 1", "Trumpet 2", "Trombone", "French Horn", "Tuba", "Brass"], id: \.self) { name in
                            preferredPartMenuButton(name)
                        }
                    }
                    Menu("Woodwinds") {
                        ForEach(["Flute", "Clarinet", "Oboe", "Alto Sax", "Tenor Sax", "Bari Sax", "Woodwinds"], id: \.self) { name in
                            preferredPartMenuButton(name)
                        }
                    }
                    Menu("Rhythm & Vocals") {
                        ForEach(["Lead Sheet", "Piano", "Keys", "Vocals", "Acoustic Guitar", "Electric Guitar", "Bass", "Drums"], id: \.self) { name in
                            preferredPartMenuButton(name)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(syncClient.settings.preferredPartName ?? "Chord Chart (Default)")
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .foregroundStyle(JellyTheme.pbBlue)
                }
            }

            HStack {
                Text("Auto-Link Flip")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker("Auto-Link Flip", selection: $syncClient.settings.autoLinkLookaheadBeats) {
                    Text("On Beat 1").tag(0)
                    Text("1 Beat Early").tag(1)
                    Text("2 Beats Early").tag(2)
                }
            }
        }
    }

    private func storageAndAboutTab(theme: StageTheme) -> some View {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return VStack(alignment: .leading, spacing: 18) {
            settingsCard(title: "Offline Cache", theme: theme) {
                Text("Your Library, Custom Sets, and Pencil notes are always preserved when clearing cached live charts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(role: .destructive) {
                    isClearCacheConfirmPresented = true
                } label: {
                    Label("Clear Cached Live Charts", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
            }

            settingsCard(title: "About", theme: theme) {
                HStack {
                    Text("Jelly Charts")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("v\(version) (\(build))")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var shouldShowPreferredPartMenuActions: Bool {
        if syncClient.settings.preferredPartName != nil { return true }
        if let current = syncClient.currentViewedVariant, !current.isDefault { return true }
        return false
    }

    private func variantMenuLabel(for variant: ChartVariantSummary) -> String {
        if variant.instrumentRole != .other &&
            variant.name.caseInsensitiveCompare(variant.instrumentRole.displayName) != .orderedSame {
            return "\(variant.name) (\(variant.instrumentRole.displayName))"
        }
        return variant.name
    }

    @ViewBuilder
    private func preferredPartMenuButton(_ name: String) -> some View {
        Button {
            syncClient.setPreferredPart(name)
        } label: {
            HStack {
                Text(name)
                if syncClient.settings.preferredPartName?.caseInsensitiveCompare(name) == .orderedSame {
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    private func variantIconName(for format: ChartSourceFormat) -> String {
        switch format {
        case .structured: return "doc.text"
        case .pdf: return "doc.richtext"
        case .musicXml: return "music.quarternote.3"
        }
    }

    private var emptyStageView: some View {
        VStack(spacing: 16) {
            Image(systemName: "music.note.list")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(song == nil ? "Connect to PeanutButter or import a chart" : "No chart attached to \"\(song?.title ?? "")\"")
                .font(.headline)
                .foregroundStyle(.secondary)
            Button("Connect to PeanutButter") {
                onOpenConnect()
            }
            .buttonStyle(.borderedProminent)
            Button("Load Demo Chart") {
                syncClient.loadDemoChart()
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Resettable Slider

private struct ResettableSlider: View {
    @Binding var value: Double
    let defaultValue: Double
    let range: ClosedRange<Double>

    @State private var liveDragFraction: CGFloat? = nil
    @State private var dragStartFraction: CGFloat? = nil
    @State private var dragIgnoredAsVertical: Bool = false

    private let thumbWidth: CGFloat = 34
    private let thumbHeight: CGFloat = 22
    private let hitWidth: CGFloat = 56
    private let hitHeight: CGFloat = 40
    private let trackHeight: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let span = max(1.0, range.upperBound - range.lowerBound)
            let clamped = min(range.upperBound, max(range.lowerBound, value))
            let committedFraction = CGFloat((clamped - range.lowerBound) / span)
            let fraction = liveDragFraction ?? committedFraction
            let usableWidth = max(1, geo.size.width - thumbWidth)
            let thumbOffset = usableWidth * fraction

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.28))
                    .frame(height: trackHeight)

                Capsule()
                    .fill(JellyTheme.pbBlue)
                    .frame(width: max(trackHeight, thumbOffset + thumbWidth * 0.5), height: trackHeight)

                ZStack {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: thumbWidth, height: thumbHeight)
                        .overlay(
                            Capsule()
                                .stroke(Color.black.opacity(0.14), lineWidth: 0.5)
                        )
                        .shadow(color: .black.opacity(0.26), radius: 3, y: 1)
                }
                .frame(width: hitWidth, height: hitHeight)
                .contentShape(Rectangle())
                .offset(x: thumbOffset - (hitWidth - thumbWidth) * 0.5)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("sliderTrack"))
                        .onChanged { drag in
                            if dragStartFraction == nil && !dragIgnoredAsVertical {
                                let dx = abs(drag.translation.width)
                                let dy = abs(drag.translation.height)
                                if dy > dx * 1.6 && dy > 5 {
                                    dragIgnoredAsVertical = true
                                    return
                                }
                                dragStartFraction = committedFraction
                            }
                            guard !dragIgnoredAsVertical, let startFrac = dragStartFraction else { return }

                            let nextFrac = min(1, max(0, startFrac + drag.translation.width / usableWidth))
                            liveDragFraction = nextFrac

                            let rawValue = range.lowerBound + Double(nextFrac) * span
                            let stepped = min(range.upperBound, max(range.lowerBound, rawValue.rounded()))
                            if value != stepped {
                                value = stepped
                            }
                        }
                        .onEnded { _ in
                            dragStartFraction = nil
                            dragIgnoredAsVertical = false
                            withAnimation(.easeOut(duration: 0.12)) {
                                liveDragFraction = nil
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.2)) {
                        liveDragFraction = nil
                        value = defaultValue
                    }
                }
            }
            .coordinateSpace(name: "sliderTrack")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 36)
    }
}

// MARK: - Isolated Section Progress Fill

private struct SectionProgressFillBackground: View {
    @ObservedObject var clock: JellyTransportClock
    let fillColor: Color

    var body: some View {
        if clock.isPlaying {
            TimelineView(.animation(paused: !clock.isPlaying)) { context in
                let progress = currentProgress(at: context.date)
                GeometryReader { geo in
                    Rectangle()
                        .fill(fillColor)
                        .frame(width: max(0, geo.size.width * progress), height: geo.size.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func currentProgress(at date: Date) -> CGFloat {
        if let start = clock.activeSectionStartTime,
           let duration = clock.activeSectionDuration,
           duration > 0.05 {
            let estimatedSongTime = clock.currentEstimatedSongTime(at: date)
            return CGFloat(max(0.0, min(1.0, (estimatedSongTime - start) / duration)))
        }

        if clock.sectionTotalBars > 0 {
            let num = Double(max(1, clock.timeSignatureNumerator))
            let den = Double(max(1, clock.timeSignatureDenominator))
            let effectiveBpm = clock.bpm > 20 ? clock.bpm : 120.0
            let beatDuration = (60.0 / effectiveBpm) * (4.0 / den)
            let subBeat = beatDuration > 0
                ? max(0.0, min(0.99, date.timeIntervalSince(clock.lastBeatDate) / beatDuration))
                : 0.0
            let barZeroBased = Double(max(0, clock.sectionBar - 1))
            let beatZeroBased = Double(max(0, clock.beat - 1))
            let totalBeats = Double(clock.sectionTotalBars) * num
            let currentBeats = (barZeroBased * num) + beatZeroBased + subBeat
            return CGFloat(max(0.0, min(1.0, currentBeats / max(1.0, totalBeats))))
        }

        return 0
    }
}

// MARK: - Isolated Beat Pill

private struct TransportBeatBadge: View {
    @ObservedObject var clock: JellyTransportClock
    let showBarBeatPill: Bool
    let showSectionBarPill: Bool

    var body: some View {
        if clock.isPlaying && (showBarBeatPill || (showSectionBarPill && clock.sectionTotalBars > 0)) {
            HStack(spacing: 8) {
                if showBarBeatPill {
                    Text(String(format: "%03d.%d", clock.bar, clock.beat))
                        .font(.subheadline.monospacedDigit().weight(.black))
                        .foregroundStyle(JellyTheme.pbBlue)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(JellyTheme.pbBlue.opacity(0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(JellyTheme.pbBlue.opacity(0.45), lineWidth: 1)
                        )
                }

                if showSectionBarPill && clock.sectionTotalBars > 0 {
                    let isLastBar = clock.sectionBar >= clock.sectionTotalBars
                    let badgeColor = isLastBar ? JellyTheme.pbAmber : JellyTheme.pbBlue
                    let textColor = isLastBar ? JellyTheme.pbAmberText : JellyTheme.pbBlue
                    Text("BAR \(clock.sectionBar)/\(clock.sectionTotalBars)")
                        .font(.subheadline.monospacedDigit().weight(.black))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(textColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(badgeColor.opacity(isLastBar ? 0.22 : 0.15))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(badgeColor.opacity(0.5), lineWidth: 1)
                        )
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

// MARK: - Wrapping Chord + Lyric Line

private struct FlowWrapLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let itemY = y + (row.height - item.size.height)
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct RowItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        let clampedProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)

        for subview in subviews {
            let natural = subview.sizeThatFits(.unspecified)
            let measured = (maxWidth.isFinite && natural.width > maxWidth)
                ? subview.sizeThatFits(clampedProposal)
                : natural
            let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
            let neededWidth = current.items.isEmpty ? size.width : (current.width + horizontalSpacing + size.width)
            if !current.items.isEmpty && neededWidth > maxWidth {
                rows.append(current)
                current = Row()
            }
            if !current.items.isEmpty {
                current.width += horizontalSpacing
            }
            current.items.append(RowItem(subview: subview, size: size))
            current.width += size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

private struct WrappingChordLineView: View {
    let segments: [ChordLyricSegment]
    let showLyrics: Bool
    let fontSize: Double
    let chordColor: Color
    let formatChord: (String) -> FormattedChord?

    private func styledChordText(raw: String) -> Text {
        guard let parts = formatChord(raw) else {
            return Text(raw)
        }
        if parts.isNashville && !parts.nashvilleSuperscriptQuality.isEmpty {
            let baseText = Text("\(parts.root)\(parts.nashvilleBaselineQuality)")
            let superText = Text(parts.nashvilleSuperscriptQuality)
                .font(.system(size: fontSize * 0.62, weight: .bold, design: .monospaced))
                .baselineOffset(fontSize * 0.26)
            if let bass = parts.bass {
                return baseText + superText + Text("/\(bass)")
            }
            return baseText + superText
        }
        return Text(parts.plainText)
    }

    var body: some View {
        let chordGap = max(10, fontSize * 0.6)
        if !showLyrics {
            FlowWrapLayout(
                horizontalSpacing: max(14, fontSize * 0.8),
                verticalSpacing: 6
            ) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    if let chord = seg.chord, !chord.isEmpty {
                        styledChordText(raw: chord)
                            .font(.system(size: fontSize * 0.88, weight: .bold, design: .monospaced))
                            .foregroundStyle(chordColor)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
        } else {
            let wordUnits = Self.buildWordUnits(from: segments)
            FlowWrapLayout(
                horizontalSpacing: 0,
                verticalSpacing: 6
            ) {
                ForEach(Array(wordUnits.enumerated()), id: \.offset) { unitIdx, unit in
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(Array(unit.enumerated()), id: \.offset) { pieceIdx, seg in
                            let isLastInLine = (unitIdx == wordUnits.count - 1) && (pieceIdx == unit.count - 1)
                            VStack(alignment: .leading, spacing: 2) {
                                if let chord = seg.chord, !chord.isEmpty {
                                    styledChordText(raw: chord)
                                        .font(.system(size: fontSize * 0.88, weight: .bold, design: .monospaced))
                                        .foregroundStyle(chordColor)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .padding(.trailing, isLastInLine ? 0 : chordGap)
                                } else {
                                    Text(" ")
                                        .font(.system(size: fontSize * 0.88, design: .monospaced))
                                }
                                Text(seg.lyric.isEmpty ? " " : seg.lyric)
                                    .font(.system(size: fontSize))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private static func buildWordUnits(from segments: [ChordLyricSegment]) -> [[ChordLyricSegment]] {
        var pieces: [ChordLyricSegment] = []
        for seg in segments {
            if seg.lyric.isEmpty {
                pieces.append(seg)
                continue
            }
            let runs = splitIntoWordRuns(seg.lyric)
            for (idx, run) in runs.enumerated() {
                pieces.append(ChordLyricSegment(chord: idx == 0 ? seg.chord : nil, lyric: run))
            }
        }

        var units: [[ChordLyricSegment]] = []
        for piece in pieces {
            guard var current = units.last,
                  let prev = current.last,
                  !prev.lyric.isEmpty,
                  !piece.lyric.isEmpty,
                  !(prev.lyric.last?.isWhitespace ?? false),
                  !(piece.lyric.first?.isWhitespace ?? false) else {
                units.append([piece])
                continue
            }
            current.append(piece)
            units[units.count - 1] = current
        }
        return units
    }

    private static func splitIntoWordRuns(_ text: String) -> [String] {
        var runs: [String] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let runStart = idx
            while idx < text.endIndex, !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            while idx < text.endIndex, text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            runs.append(String(text[runStart..<idx]))
        }
        return runs
    }
}

// MARK: - PDFKit Fallback View

private final class InvertedPDFPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let bounds = self.bounds(for: box)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(bounds)
        super.draw(with: box, to: context)
        context.setBlendMode(.difference)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(bounds)
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

private final class InvertedPDFDocument: PDFDocument {
    override var pageClass: AnyClass {
        InvertedPDFPage.self
    }
}

@MainActor
private enum PDFDocumentCache {
    private static var entries: [String: PDFDocument] = [:]
    private static var order: [String] = []
    private static let maxEntries = 12

    static func document(songId: UUID, pdfData: Data, invertColors: Bool) -> PDFDocument? {
        let key = "\(songId.uuidString)_\(pdfData.count)_\(invertColors)"
        if let cached = entries[key] {
            return cached
        }
        let doc = invertColors ? InvertedPDFDocument(data: pdfData) : PDFDocument(data: pdfData)
        guard let doc else { return nil }
        entries[key] = doc
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > maxEntries, let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        return doc
    }
}

private struct PDFChartRepresentable: UIViewRepresentable {
    let songId: UUID
    let drawingKey: String
    let pdfData: Data
    let chart: SongChart
    let resolvedSections: [ResolvedChartSection]
    let activeSectionId: UUID?
    let manualScrollTarget: UUID?
    let showAnnotations: Bool
    let isEditingInk: Bool
    let invertColors: Bool
    let scrollDirection: PdfScrollDirection
    let onClearManualScroll: () -> Void
    let onNavigateSong: (Int) -> Void

    final class Coordinator: NSObject, PDFPageOverlayViewProvider, PKCanvasViewDelegate, UIGestureRecognizerDelegate {
        var loadedSongId: UUID?
        var loadedPDFByteCount: Int = 0
        var loadedInvertColors: Bool = false
        var loadedScrollDirection: PdfScrollDirection = .vertical
        var lastScrolledArrangementSectionId: UUID?
        var lastManualScrollId: UUID?
        var songId: UUID
        var drawingKey: String
        var showAnnotations: Bool
        var isEditingInk: Bool
        var invertColors: Bool
        var scrollDirection: PdfScrollDirection
        var onNavigateSong: (Int) -> Void
        weak var pdfView: PDFView?
        private var boundaryPanStartPageIndex: Int?
        var pageCanvases: [Int: PKCanvasView] = [:]
        var pageKeys: [ObjectIdentifier: String] = [:]
        var isReloadingCanvas = false
        let toolPicker = PKToolPicker()

        init(
            songId: UUID,
            drawingKey: String,
            showAnnotations: Bool,
            isEditingInk: Bool,
            invertColors: Bool,
            scrollDirection: PdfScrollDirection,
            onNavigateSong: @escaping (Int) -> Void
        ) {
            self.songId = songId
            self.drawingKey = drawingKey
            self.showAnnotations = showAnnotations
            self.isEditingInk = isEditingInk
            self.invertColors = invertColors
            self.scrollDirection = scrollDirection
            self.onNavigateSong = onNavigateSong
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            scrollDirection == .horizontal && !isEditingInk
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handleBoundaryPan(_ gesture: UIPanGestureRecognizer) {
            guard scrollDirection == .horizontal,
                  !isEditingInk,
                  let pdfView,
                  let doc = pdfView.document,
                  doc.pageCount > 0 else {
                boundaryPanStartPageIndex = nil
                return
            }

            switch gesture.state {
            case .began:
                boundaryPanStartPageIndex = pdfView.currentPage.flatMap { doc.index(for: $0) } ?? 0
            case .ended:
                defer { boundaryPanStartPageIndex = nil }
                guard let startIdx = boundaryPanStartPageIndex,
                      let currentPage = pdfView.currentPage else { return }
                let currentIdx = doc.index(for: currentPage)
                guard currentIdx == startIdx else { return }

                let fitScale = pdfView.scaleFactorForSizeToFit
                if fitScale > 0 && pdfView.scaleFactor > fitScale * 1.05 {
                    return
                }

                let translation = gesture.translation(in: pdfView)
                let velocity = gesture.velocity(in: pdfView)
                guard abs(translation.x) > abs(translation.y) * 1.2,
                      abs(translation.x) > 55 || abs(velocity.x) > 350 else {
                    return
                }

                if translation.x < 0 && startIdx >= doc.pageCount - 1 {
                    onNavigateSong(1)
                } else if translation.x > 0 && startIdx == 0 {
                    onNavigateSong(-1)
                }
            case .cancelled, .failed:
                boundaryPanStartPageIndex = nil
            default:
                break
            }
        }

        func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
            let pageIndex = view.document?.index(for: page) ?? 0
            let pageKey = "\(drawingKey)_page_\(pageIndex)"
            let canvas = pageCanvases[pageIndex] ?? PKCanvasView()
            canvas.backgroundColor = .clear
            canvas.isOpaque = false
            canvas.isScrollEnabled = false
            canvas.drawingPolicy = .default
            canvas.delegate = self
            canvas.isHidden = !showAnnotations
            canvas.isUserInteractionEnabled = showAnnotations && isEditingInk

            isReloadingCanvas = true
            let fallback: UUID? = pageIndex == 0 ? songId : nil
            if let data = OfflineChartStore.shared.loadDrawingData(forDrawingKey: pageKey, legacyFallbackSongId: fallback),
               let drawing = try? PKDrawing(data: data) {
                canvas.drawing = drawing
            } else {
                canvas.drawing = PKDrawing()
            }
            isReloadingCanvas = false

            pageCanvases[pageIndex] = canvas
            pageKeys[ObjectIdentifier(canvas)] = pageKey
            return canvas
        }

        func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
            if let canvas = overlayView as? PKCanvasView {
                pageKeys.removeValue(forKey: ObjectIdentifier(canvas))
            }
            if let pageIndex = pdfView.document?.index(for: page) {
                pageCanvases.removeValue(forKey: pageIndex)
            }
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            guard !isReloadingCanvas,
                  let key = pageKeys[ObjectIdentifier(canvasView)] else { return }
            let data = canvasView.drawing.dataRepresentation()
            Task { @MainActor in
                OfflineChartStore.shared.saveDrawingData(data, forDrawingKey: key)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            songId: songId,
            drawingKey: drawingKey,
            showAnnotations: showAnnotations,
            isEditingInk: isEditingInk,
            invertColors: invertColors,
            scrollDirection: scrollDirection,
            onNavigateSong: onNavigateSong
        )
    }

    private func makeDocument() -> PDFDocument? {
        PDFDocumentCache.document(songId: songId, pdfData: pdfData, invertColors: invertColors)
    }

    private func applyScrollDirection(_ pdfView: PDFView, direction: PdfScrollDirection) {
        switch direction {
        case .horizontal:
            pdfView.displayDirection = .horizontal
            pdfView.displayMode = .singlePage
            pdfView.usePageViewController(
                true,
                withViewOptions: [UIPageViewController.OptionsKey.interPageSpacing: 16]
            )
            pdfView.pageBreakMargins = .zero
            pdfView.autoScales = true
        case .vertical:
            pdfView.usePageViewController(false, withViewOptions: nil)
            pdfView.displayMode = .singlePageContinuous
            pdfView.displayDirection = .vertical
            pdfView.pageBreakMargins = .zero
            pdfView.autoScales = true
        }
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        applyScrollDirection(view, direction: scrollDirection)
        view.backgroundColor = invertColors ? .black : .clear
        view.pageShadowsEnabled = !invertColors
        view.pageOverlayViewProvider = context.coordinator
        view.isInMarkupMode = showAnnotations && isEditingInk
        view.document = makeDocument()
        view.autoScales = true
        let boundaryPan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleBoundaryPan(_:))
        )
        boundaryPan.cancelsTouchesInView = false
        boundaryPan.delegate = context.coordinator
        view.addGestureRecognizer(boundaryPan)
        context.coordinator.pdfView = view
        context.coordinator.loadedSongId = songId
        context.coordinator.loadedPDFByteCount = pdfData.count
        context.coordinator.loadedInvertColors = invertColors
        context.coordinator.loadedScrollDirection = scrollDirection
        return view
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.songId = songId
        coordinator.showAnnotations = showAnnotations
        coordinator.isEditingInk = isEditingInk
        coordinator.invertColors = invertColors
        coordinator.scrollDirection = scrollDirection
        coordinator.onNavigateSong = onNavigateSong

        let desiredBg: UIColor = invertColors ? .black : .clear
        if pdfView.backgroundColor != desiredBg {
            pdfView.backgroundColor = desiredBg
        }
        if pdfView.pageShadowsEnabled != !invertColors {
            pdfView.pageShadowsEnabled = !invertColors
        }

        if coordinator.loadedScrollDirection != scrollDirection {
            let preservedPageIndex = pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) }
            applyScrollDirection(pdfView, direction: scrollDirection)
            pdfView.pageOverlayViewProvider = coordinator
            pdfView.autoScales = true
            coordinator.loadedScrollDirection = scrollDirection
            if let idx = preservedPageIndex, let page = pdfView.document?.page(at: idx) {
                pdfView.go(to: page)
            }
        }

        let drawingKeyChanged = coordinator.drawingKey != drawingKey
        coordinator.drawingKey = drawingKey

        let songOrDataChanged = coordinator.loadedSongId != songId || coordinator.loadedPDFByteCount != pdfData.count || pdfView.document == nil
        let invertChanged = coordinator.loadedInvertColors != invertColors

        if songOrDataChanged || invertChanged {
            let preservedPageIndex = !songOrDataChanged
                ? pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) }
                : nil
            coordinator.pageCanvases.removeAll()
            coordinator.pageKeys.removeAll()
            let newDoc = makeDocument()
            pdfView.document = newDoc
            pdfView.autoScales = true
            coordinator.loadedSongId = songId
            coordinator.loadedPDFByteCount = pdfData.count
            coordinator.loadedInvertColors = invertColors
            if songOrDataChanged {
                coordinator.lastScrolledArrangementSectionId = nil
                coordinator.lastManualScrollId = nil
            } else if let idx = preservedPageIndex, let page = newDoc?.page(at: idx) {
                pdfView.go(to: page)
            }
        } else if drawingKeyChanged {
            coordinator.isReloadingCanvas = true
            for (pageIndex, canvas) in coordinator.pageCanvases {
                let pageKey = "\(drawingKey)_page_\(pageIndex)"
                coordinator.pageKeys[ObjectIdentifier(canvas)] = pageKey
                let fallback: UUID? = pageIndex == 0 ? songId : nil
                if let data = OfflineChartStore.shared.loadDrawingData(forDrawingKey: pageKey, legacyFallbackSongId: fallback),
                   let drawing = try? PKDrawing(data: data) {
                    canvas.drawing = drawing
                } else {
                    canvas.drawing = PKDrawing()
                }
            }
            coordinator.isReloadingCanvas = false
        }

        let editingEnabled = showAnnotations && isEditingInk
        if pdfView.isInMarkupMode != editingEnabled {
            pdfView.isInMarkupMode = editingEnabled
        }

        let currentPageIndex = pdfView.currentPage.flatMap { pdfView.document?.index(for: $0) }
        for (pageIndex, canvas) in coordinator.pageCanvases {
            canvas.isHidden = !showAnnotations
            canvas.isUserInteractionEnabled = editingEnabled
            coordinator.toolPicker.setVisible(editingEnabled, forFirstResponder: canvas)
            coordinator.toolPicker.addObserver(canvas)
            if editingEnabled && pageIndex == (currentPageIndex ?? pageIndex) {
                if !canvas.isFirstResponder {
                    canvas.becomeFirstResponder()
                }
            } else if !editingEnabled && canvas.isFirstResponder {
                canvas.resignFirstResponder()
            }
        }

        if let manual = manualScrollTarget, manual != coordinator.lastManualScrollId {
            coordinator.lastManualScrollId = manual
            scroll(pdfView: pdfView, toArrangementSectionId: manual)
            DispatchQueue.main.async {
                onClearManualScroll()
            }
            return
        }

        if manualScrollTarget == nil {
            coordinator.lastManualScrollId = nil
        }

        if let active = activeSectionId, active != coordinator.lastScrolledArrangementSectionId {
            coordinator.lastScrolledArrangementSectionId = active
            scroll(pdfView: pdfView, toArrangementSectionId: active)
        }
    }

    private func scroll(pdfView: PDFView, toArrangementSectionId sectionId: UUID) {
        guard !chart.pdfSectionAnchors.isEmpty,
              let doc = pdfView.document else {
            return
        }
        let chartSectionId = resolvedSections.first(where: { $0.arrangementSection.id == sectionId })?.chartSection?.id
        let anchor = chart.pdfSectionAnchors.first(where: {
            $0.chartSectionId == chartSectionId || $0.chartSectionId == sectionId
        })
        let pageIndex = anchor?.pageIndex ?? 0
        let normalizedY = anchor?.normalizedY ?? 0.0
        guard pageIndex >= 0,
              pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex) else {
            return
        }
        let bounds = page.bounds(for: .cropBox)
        let yPoint = bounds.minY + bounds.height * (1.0 - normalizedY)
        pdfView.go(to: PDFDestination(page: page, at: CGPoint(x: bounds.minX, y: yPoint)))
    }
}

// MARK: - PencilKit Ink Annotations

private struct PencilAnnotationOverlay: UIViewRepresentable {
    let drawingKey: String
    let legacyFallbackSongId: UUID
    let isEditingInk: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(drawingKey: drawingKey)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .default
        canvas.delegate = context.coordinator
        if let data = OfflineChartStore.shared.loadDrawingData(forDrawingKey: drawingKey, legacyFallbackSongId: legacyFallbackSongId),
           let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
        }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if context.coordinator.drawingKey != drawingKey {
            context.coordinator.drawingKey = drawingKey
            if let data = OfflineChartStore.shared.loadDrawingData(forDrawingKey: drawingKey, legacyFallbackSongId: legacyFallbackSongId),
               let drawing = try? PKDrawing(data: data) {
                canvas.drawing = drawing
            } else {
                canvas.drawing = PKDrawing()
            }
        }

        context.coordinator.toolPicker.setVisible(isEditingInk, forFirstResponder: canvas)
        context.coordinator.toolPicker.addObserver(canvas)
        if isEditingInk {
            canvas.becomeFirstResponder()
        } else {
            canvas.resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var drawingKey: String
        let toolPicker = PKToolPicker()

        init(drawingKey: String) {
            self.drawingKey = drawingKey
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let data = canvasView.drawing.dataRepresentation()
            let key = self.drawingKey
            Task { @MainActor in
                OfflineChartStore.shared.saveDrawingData(data, forDrawingKey: key)
            }
        }
    }
}

// MARK: - Color Hex Helper

private extension Color {
    init?(hex: String?) {
        guard var clean = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if clean.hasPrefix("#") { clean.removeFirst() }
        guard clean.count == 6, let rgb = UInt64(clean, radix: 16) else { return nil }
        let r = Double((rgb >> 16) & 0xFF) / 255.0
        let g = Double((rgb >> 8) & 0xFF) / 255.0
        let b = Double(rgb & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
