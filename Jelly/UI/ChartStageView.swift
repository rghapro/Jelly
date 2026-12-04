import SwiftUI
import PDFKit
import PencilKit
import JellyChartKit

struct ChartStageView: View {
    @ObservedObject var syncClient: JellySyncClient
    let onOpenConnect: () -> Void

    @State private var isSettingsPopoverPresented: Bool = false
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

    var body: some View {
        VStack(spacing: 0) {
            stageHeaderBar

            if syncClient.isShowingLookaheadForSkippedSong,
               syncClient.liveSongSummary?.skipInCharts != true {
                HStack(spacing: 8) {
                    Text("UP NEXT")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.cyan)
                        .clipShape(Capsule())
                    Text("Now Playing: \(syncClient.liveSongSummary?.title ?? "Skipped Track") (Skipped)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.indigo.opacity(0.75))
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
                .scrollDisabled(isEditingInk)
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
        .background(syncClient.settings.darkStageTheme ? Color.black : Color(white: 0.97))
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
                    .background(Color.cyan.opacity(0.85))
                }

                ZStack {
                    if pageChart.sourceFormat == .pdf, let pdfData = syncClient.pdfData(for: pageSong) {
                        PDFChartRepresentable(
                            songId: pageSong.songId,
                            pdfData: pdfData,
                            chart: pageChart,
                            resolvedSections: resolvedSections,
                            activeSectionId: isLiveFollowedPage ? syncClient.activeSectionId : nil,
                            manualScrollTarget: isViewedPage ? scrollProxyTarget : nil,
                            onClearManualScroll: { scrollProxyTarget = nil }
                        )
                    } else if pageChart.sourceFormat == .musicXml, let xmlData = syncClient.musicXmlData(for: pageSong) {
                        let rawDelta = pageBaseKey.semitones(to: pageLiveKey) - syncClient.settings.capo
                        let normalizedDelta = ((rawDelta % 12) + 12) % 12
                        let signedDelta = normalizedDelta > 6 ? normalizedDelta - 12 : normalizedDelta
                        let zoom = min(1.6, max(0.65, syncClient.settings.fontSize / 18.0))
                        MusicXmlStageContainer(
                            clock: syncClient.transportClock,
                            chartKey: pageDrawingKey,
                            musicXmlData: xmlData,
                            chart: pageChart,
                            resolvedSections: resolvedSections,
                            transposeSemitones: signedDelta,
                            darkTheme: syncClient.settings.darkStageTheme,
                            zoomScale: zoom,
                            activeSectionId: isLiveFollowedPage ? syncClient.activeSectionId : nil,
                            manualScrollTarget: isViewedPage ? scrollProxyTarget : nil,
                            onClearManualScroll: { scrollProxyTarget = nil }
                        )
                    } else {
                        structuredChartScrollView(
                            songId: pageSong.songId,
                            groupedSections: groupedSections,
                            baseKey: pageBaseKey,
                            targetKey: pageLiveKey,
                            notationMode: syncClient.settings.effectiveNotationMode(for: pageSong.songId),
                            isLiveActive: isLiveFollowedPage,
                            isViewedPage: isViewedPage
                        )
                        .id(pageDrawingKey)
                    }

                    if syncClient.settings.showAnnotations {
                        PencilAnnotationOverlay(
                            drawingKey: pageDrawingKey,
                            legacyFallbackSongId: pageSong.songId,
                            isEditingInk: isEditingInk && isViewedPage
                        )
                        .allowsHitTesting(isEditingInk && isViewedPage)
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
        VStack(alignment: .leading, spacing: 4) {
            // Row 1: Title + Capped Chart Switcher + Actions (fixed 32pt height)
            HStack(spacing: 12) {
                Text(song?.title ?? "Jelly Charts")
                    .font(.title3.bold())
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
                                .font(.caption2.weight(.bold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: 180)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Capsule())
                    }
                }

                if let song, syncClient.currentViewedChart?.sourceFormat == .structured {
                    let activeNotation = syncClient.settings.effectiveNotationMode(for: song.songId)
                    Button {
                        let nextMode: ChordNotationMode = activeNotation == .nashvilleNumbers ? .chords : .nashvilleNumbers
                        syncClient.settings.setNotationMode(nextMode, for: song.songId)
                    } label: {
                        Text(activeNotation == .nashvilleNumbers ? "123" : "Chords")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(activeNotation == .nashvilleNumbers ? Color.cyan : .primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(activeNotation == .nashvilleNumbers ? Color.cyan.opacity(0.18) : Color.primary.opacity(0.08))
                            .clipShape(Capsule())
                    }
                    .help("Toggle Chords / Nashville Numbers for this song")
                }

                if song != nil {
                    Button {
                        isEditingInk.toggle()
                    } label: {
                        Image(systemName: isEditingInk ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle")
                            .font(.title3)
                            .foregroundStyle(isEditingInk ? .orange : .primary)
                    }
                    .help("Toggle Apple Pencil Annotations")
                }

                Button {
                    isSettingsPopoverPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.title3)
                }
                .popover(isPresented: $isSettingsPopoverPresented) {
                    musicianSettingsPopover
                }
            }
            .frame(height: 32)

            // Row 2: Full-Width Metadata Row (fixed 26pt height — zero jump when pills appear/hide)
            HStack(spacing: 10) {
                Text(formattedKeyBadge)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.cyan)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if syncClient.liveBPM > 0 {
                    Text("\(JellySyncClient.formatBPM(syncClient.liveBPM)) BPM • \(syncClient.liveTimeSignature)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if !syncClient.isShowingLookaheadForSkippedSong {
                    TransportBeatBadge(clock: syncClient.transportClock)
                }
                if syncClient.isLoopActive {
                    Label(syncClient.loopMode == "infinite" ? "∞ Loop" : "1x Loop", systemImage: "repeat")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 26)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var formattedKeyBadge: String {
        if syncClient.settings.effectiveNotationMode(for: song?.songId) == .nashvilleNumbers {
            return "Key: \(effectiveLiveKey.displayName) (NNS)"
        }
        if syncClient.settings.capo > 0 {
            let shapeKey = effectiveLiveKey.transposed(bySemitones: -syncClient.settings.capo)
            return "Key: \(effectiveLiveKey.displayName) (Capo \(syncClient.settings.capo) → \(shapeKey.displayName))"
        }
        return "Key: \(effectiveLiveKey.displayName)"
    }

    // MARK: - Section Pills Strip

    private func sectionPillsStrip(_ resolved: [ResolvedChartSection], isLiveActive: Bool = true) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(resolved) { item in
                    let isActive = isLiveActive && syncClient.activeSectionId == item.arrangementSection.id
                    let isEnqueued = isLiveActive && syncClient.enqueuedSectionId == item.arrangementSection.id
                    let isNext = isLiveActive && syncClient.nextSectionId == item.arrangementSection.id
                    let pillColor = Color(hex: item.arrangementSection.colorHex) ?? .gray

                    Button {
                        scrollProxyTarget = item.arrangementSection.id
                    } label: {
                        Text(item.arrangementSection.abbreviation)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(pillColor.opacity(isActive ? 1.0 : 0.45))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(
                                        isEnqueued ? Color.orange : (isActive ? Color.white : (isNext ? Color.cyan : Color.clear)),
                                        lineWidth: isEnqueued || isActive ? 2.5 : 1.5
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color.black.opacity(syncClient.settings.darkStageTheme ? 0.25 : 0.05))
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
        groupedSections: [GroupedChartSection],
        baseKey: MusicalKey? = nil,
        targetKey: MusicalKey? = nil,
        notationMode: ChordNotationMode,
        isLiveActive: Bool = true,
        isViewedPage: Bool = true
    ) -> some View {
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
                                notationMode: notationMode,
                                isLiveActive: isLiveActive
                            )
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(groupedSections) { group in
                                sectionCard(group, baseKey: baseKey, targetKey: targetKey, notationMode: notationMode, isLiveActive: isLiveActive)
                                    .id(group.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .contentMargins(.vertical, 18, for: .scrollContent)
            .onAppear {
                if isLiveActive, syncClient.isFollowingLive, let activeId = syncClient.activeSectionId {
                    DispatchQueue.main.async {
                        scrollToSection(activeId, groupedSections: groupedSections, proxy: proxy, animated: false)
                    }
                }
            }
            .onChange(of: syncClient.activeSectionId) { _, newId in
                guard isLiveActive, syncClient.isFollowingLive, let newId else { return }
                scrollToSection(newId, groupedSections: groupedSections, proxy: proxy, animated: true)
            }
            .onChange(of: scrollProxyTarget) { _, target in
                guard isViewedPage, let target else { return }
                scrollToSection(target, groupedSections: groupedSections, proxy: proxy, animated: true)
                scrollProxyTarget = nil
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
        notationMode: ChordNotationMode,
        isLiveActive: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(groups) { group in
                if isEditingInk {
                    sectionCard(group, baseKey: baseKey, targetKey: targetKey, notationMode: notationMode, isLiveActive: isLiveActive)
                        .id(group.id)
                } else {
                    sectionCard(group, baseKey: baseKey, targetKey: targetKey, notationMode: notationMode, isLiveActive: isLiveActive)
                        .id(group.id)
                        .draggable(group.id.uuidString)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(targetedDropColumn == columnIndex ? Color.cyan.opacity(0.08) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    targetedDropColumn == columnIndex ? Color.cyan.opacity(0.7) : Color.clear,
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
        notationMode: ChordNotationMode,
        isLiveActive: Bool = true
    ) -> some View {
        let isActive = isLiveActive && group.contains(arrangementSectionId: syncClient.activeSectionId)
        let isEnqueued = isLiveActive && group.contains(arrangementSectionId: syncClient.enqueuedSectionId)
        let accent = Color(hex: group.primaryArrangementSection.colorHex) ?? .cyan

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(group.primaryArrangementSection.name.uppercased())
                    .font(.system(size: max(12, syncClient.settings.fontSize * 0.72), weight: .heavy))
                    .foregroundStyle(accent)
                if let sliceLabel = group.sliceLabel {
                    Text(sliceLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18))
                        .clipShape(Capsule())
                }
                if group.spanCount > 1 {
                    if isActive, let partIdx = group.activePartIndex(for: syncClient.activeSectionId) {
                        Text("\(partIdx + 1) / \(group.spanCount)")
                            .font(.caption2.weight(.black).monospacedDigit())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent)
                            .clipShape(Capsule())
                    } else {
                        Text("×\(group.spanCount)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.2))
                            .clipShape(Capsule())
                    }
                }
                if isEnqueued {
                    Text("QUEUED")
                        .font(.caption2.weight(.black))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange)
                        .clipShape(Capsule())
                }
                Spacer()
            }

            if let chartSection = group.chartSection {
                ForEach(chartSection.lines) { line in
                    chartLineView(line, baseKey: baseKey, targetKey: targetKey, notationMode: notationMode)
                }
            } else {
                Text("—")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(syncClient.settings.darkStageTheme ? Color.white.opacity(isActive ? 0.12 : 0.07) : Color.black.opacity(isActive ? 0.06 : 0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(
                    isEnqueued ? Color.orange : (isActive ? accent : (syncClient.settings.darkStageTheme ? Color.white.opacity(0.14) : Color.black.opacity(0.08))),
                    lineWidth: isEnqueued || isActive ? 2 : 1
                )
        )
        .clipped()
    }

    @ViewBuilder
    private func chartLineView(
        _ line: ChartLine,
        baseKey: MusicalKey? = nil,
        targetKey: MusicalKey? = nil,
        notationMode: ChordNotationMode
    ) -> some View {
        let fontSize = syncClient.settings.fontSize
        let chordColor = syncClient.settings.darkStageTheme ? Color(red: 0.99, green: 0.78, blue: 0.28) : Color(red: 0.76, green: 0.38, blue: 0.02)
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
                            capo: syncClient.settings.capo,
                            notation: notationMode,
                            accidentalPreference: syncClient.settings.accidentalPreference
                        )
                    }
                )
            }
        }
    }

    // MARK: - Settings Popover & Empty State

    private var musicianSettingsPopover: some View {
        Form {
            Section("Chords & Capo") {
                if let songId = song?.songId {
                    HStack {
                        Text("This Song")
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

                Picker("Default (All Songs)", selection: $syncClient.settings.notationMode) {
                    Text("Chords").tag(ChordNotationMode.chords)
                    Text("Nashville Numbers").tag(ChordNotationMode.nashvilleNumbers)
                }
                .pickerStyle(.segmented)

                Stepper("Capo: \(syncClient.settings.capo)", value: $syncClient.settings.capo, in: 0...7)

                Picker("Accidentals", selection: $syncClient.settings.accidentalPreference) {
                    Text("Auto").tag(AccidentalPreference.auto)
                    Text("Flats (b)").tag(AccidentalPreference.flats)
                    Text("Sharps (#)").tag(AccidentalPreference.sharps)
                }
            }

            Section("Layout") {
                Picker("Display", selection: $syncClient.settings.displayMode) {
                    Text("Chords + Lyrics").tag(ChartDisplayMode.chordsAndLyrics)
                    Text("Chords Only").tag(ChartDisplayMode.chordsOnly)
                    Text("Lyrics Only").tag(ChartDisplayMode.lyricsOnly)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Text Size")
                        Spacer()
                        Text("\(Int(syncClient.settings.fontSize)) pt")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ResettableTextSizeSlider(
                        value: $syncClient.settings.fontSize,
                        defaultValue: 18.0,
                        range: 13...30
                    )
                    .frame(height: 30)
                }

                Toggle("2-Column Layout", isOn: $syncClient.settings.twoColumnLayout)
                if syncClient.settings.twoColumnLayout,
                   let songId = song?.songId,
                   syncClient.settings.columnOverridesBySongId[songId] != nil {
                    Button("Reset Column Layout", role: .destructive) {
                        syncClient.settings.columnOverridesBySongId.removeValue(forKey: songId)
                    }
                }
                Toggle("Dark Stage Theme", isOn: $syncClient.settings.darkStageTheme)
                Toggle("Show Pencil Notes", isOn: $syncClient.settings.showAnnotations)
            }

            Section("Live Sync") {
                Toggle("Skip Songs Without Charts", isOn: $syncClient.settings.skipSongsWithoutCharts)
                Toggle("Auto-Save Synced Charts", isOn: $syncClient.settings.autoSaveSyncedChartsToLibrary)
                HStack {
                    Text("Preferred Part")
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
                        .foregroundStyle(.secondary)
                    }
                }
                Picker("Auto-Link Flip", selection: $syncClient.settings.autoLinkLookaheadBeats) {
                    Text("On Beat 1").tag(0)
                    Text("1 Beat Early").tag(1)
                    Text("2 Beats Early").tag(2)
                }
            }
        }
        .frame(width: 320, height: 590)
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

// MARK: - Resettable Text Size Slider

private struct ResettableTextSizeSlider: UIViewRepresentable {
    @Binding var value: Double
    let defaultValue: Double
    let range: ClosedRange<Double>

    func makeCoordinator() -> Coordinator {
        Coordinator(value: $value, defaultValue: defaultValue)
    }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.value = Float(value)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        slider.addGestureRecognizer(doubleTap)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        let target = Float(value)
        if abs(slider.value - target) > 0.01 {
            slider.setValue(target, animated: false)
        }
    }

    final class Coordinator: NSObject {
        @Binding var value: Double
        let defaultValue: Double

        init(value: Binding<Double>, defaultValue: Double) {
            _value = value
            self.defaultValue = defaultValue
        }

        @objc func valueChanged(_ sender: UISlider) {
            let stepped = Double(sender.value.rounded())
            if abs(Double(sender.value) - stepped) > 0.001 {
                sender.value = Float(stepped)
            }
            if value != stepped {
                value = stepped
            }
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            if let slider = recognizer.view as? UISlider {
                slider.setValue(Float(defaultValue), animated: true)
            }
            value = defaultValue
        }
    }
}

// MARK: - Isolated Beat Pill

private struct TransportBeatBadge: View {
    @ObservedObject var clock: JellyTransportClock

    var body: some View {
        if clock.isPlaying {
            HStack(spacing: 6) {
                Text(String(format: "%03d.%d", clock.bar, clock.beat))
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.cyan.opacity(0.2))
                    .clipShape(Capsule())

                if clock.sectionTotalBars > 0 {
                    let isLastBar = clock.sectionBar >= clock.sectionTotalBars
                    Text("Bar \(clock.sectionBar)/\(clock.sectionTotalBars)")
                        .font(.subheadline.monospacedDigit().weight(.bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isLastBar ? .orange : .cyan)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background((isLastBar ? Color.orange : Color.cyan).opacity(isLastBar ? 0.28 : 0.18))
                        .clipShape(Capsule())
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

private struct PDFChartRepresentable: UIViewRepresentable {
    let songId: UUID
    let pdfData: Data
    let chart: SongChart
    let resolvedSections: [ResolvedChartSection]
    let activeSectionId: UUID?
    let manualScrollTarget: UUID?
    let onClearManualScroll: () -> Void

    final class Coordinator {
        var loadedSongId: UUID?
        var loadedPDFByteCount: Int = 0
        var lastScrolledArrangementSectionId: UUID?
        var lastHighlightedSectionId: UUID?
        var lastManualScrollId: UUID?
        var activeHighlight: (page: PDFPage, annotation: PDFAnnotation)?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(data: pdfData)
        context.coordinator.loadedSongId = songId
        context.coordinator.loadedPDFByteCount = pdfData.count
        return view
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.loadedSongId != songId || coordinator.loadedPDFByteCount != pdfData.count || pdfView.document == nil {
            clearHighlight(coordinator: coordinator)
            pdfView.document = PDFDocument(data: pdfData)
            coordinator.loadedSongId = songId
            coordinator.loadedPDFByteCount = pdfData.count
            coordinator.lastScrolledArrangementSectionId = nil
            coordinator.lastHighlightedSectionId = nil
            coordinator.lastManualScrollId = nil
        }

        if activeSectionId != coordinator.lastHighlightedSectionId {
            coordinator.lastHighlightedSectionId = activeSectionId
            updateSectionHighlight(pdfView: pdfView, activeSectionId: activeSectionId, coordinator: coordinator)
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

    private func clearHighlight(coordinator: Coordinator) {
        if let existing = coordinator.activeHighlight {
            existing.page.removeAnnotation(existing.annotation)
            coordinator.activeHighlight = nil
        }
    }

    private func updateSectionHighlight(pdfView: PDFView, activeSectionId: UUID?, coordinator: Coordinator) {
        clearHighlight(coordinator: coordinator)
        guard let sectionId = activeSectionId,
              !chart.pdfSectionAnchors.isEmpty,
              let doc = pdfView.document else {
            return
        }
        let chartSectionId = resolvedSections.first(where: { $0.arrangementSection.id == sectionId })?.chartSection?.id
        guard let anchor = chart.pdfSectionAnchors.first(where: {
            $0.chartSectionId == chartSectionId || $0.chartSectionId == sectionId
        }) else {
            return
        }
        let pageIndex = anchor.pageIndex
        guard pageIndex >= 0,
              pageIndex < doc.pageCount,
              let page = doc.page(at: pageIndex) else {
            return
        }

        let nextOnPage = chart.pdfSectionAnchors
            .filter { $0.pageIndex == pageIndex && $0.normalizedY > anchor.normalizedY + 0.02 }
            .map(\.normalizedY)
            .min()
        let endNormalizedY: Double = if let nextY = nextOnPage {
            min(1.0, max(anchor.normalizedY + 0.08, nextY - 0.01))
        } else {
            min(1.0, anchor.normalizedY + 0.22)
        }

        let bounds = page.bounds(for: .cropBox)
        let topY = bounds.minY + bounds.height * (1.0 - anchor.normalizedY)
        let bottomY = bounds.minY + bounds.height * (1.0 - endNormalizedY)
        let rect = CGRect(
            x: bounds.minX + 12,
            y: bottomY,
            width: max(20, bounds.width - 24),
            height: max(12, topY - bottomY)
        )

        let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        annotation.color = UIColor.systemCyan.withAlphaComponent(0.55)
        annotation.interiorColor = UIColor.systemCyan.withAlphaComponent(0.14)
        let border = PDFBorder()
        border.lineWidth = 2.0
        annotation.border = border

        page.addAnnotation(annotation)
        coordinator.activeHighlight = (page, annotation)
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
        canvas.drawingPolicy = .anyInput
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
