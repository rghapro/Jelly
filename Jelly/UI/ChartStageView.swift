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

            if let song, let chart {
                let resolvedSections = SectionMapper.resolve(arrangementSections: song.sections, chart: chart)
                let groupedSections = SectionMapper.groupConsecutive(resolvedSections)

                sectionPillsStrip(resolvedSections)

                if let enqueuedName = syncClient.enqueuedSectionName {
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

                if let cue = syncClient.activeDirectionalCue {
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
                    if chart.sourceFormat == .pdf, let pdfData = syncClient.currentViewedPDF {
                        PDFChartRepresentable(
                            songId: song.songId,
                            pdfData: pdfData,
                            chart: chart,
                            resolvedSections: resolvedSections,
                            activeSectionId: syncClient.isFollowingLive ? syncClient.activeSectionId : nil,
                            manualScrollTarget: scrollProxyTarget,
                            onClearManualScroll: { scrollProxyTarget = nil }
                        )
                    } else {
                        structuredChartScrollView(songId: song.songId, groupedSections: groupedSections)
                            .id(song.songId)
                    }

                    if syncClient.settings.showAnnotations {
                        PencilAnnotationOverlay(
                            songId: song.songId,
                            isEditingInk: isEditingInk
                        )
                        .allowsHitTesting(isEditingInk)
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

    private func advanceSong(by delta: Int) {
        guard let songs = syncClient.setlist?.songs, !songs.isEmpty, delta != 0 else { return }
        let step = delta > 0 ? 1 : -1
        var candidate = syncClient.viewedSongIndex + step
        while candidate >= 0 && candidate < songs.count {
            if !songs[candidate].skipInCharts {
                syncClient.selectSong(at: candidate)
                return
            }
            candidate += step
        }
    }

    // MARK: - Header Bar

    private var stageHeaderBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(song?.title ?? "Jelly Charts")
                    .font(.title3.bold())
                    .lineLimit(1)
                HStack(spacing: 10) {
                    Text(formattedKeyBadge)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.cyan)
                    if syncClient.liveBPM > 0 {
                        Text("\(JellySyncClient.formatBPM(syncClient.liveBPM)) BPM • \(syncClient.liveTimeSignature)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if !syncClient.isShowingLookaheadForSkippedSong {
                        TransportBeatBadge(clock: syncClient.transportClock)
                    }
                    if syncClient.isLoopActive {
                        Label(syncClient.loopMode == "infinite" ? "∞ Loop" : "1x Loop", systemImage: "repeat")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                    }
                }
            }

            Spacer()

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
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var formattedKeyBadge: String {
        if syncClient.settings.notationMode == .nashvilleNumbers {
            return "Key: \(effectiveLiveKey.displayName) (NNS)"
        }
        if syncClient.settings.capo > 0 {
            let shapeKey = effectiveLiveKey.transposed(bySemitones: -syncClient.settings.capo)
            return "Key: \(effectiveLiveKey.displayName) (Capo \(syncClient.settings.capo) → \(shapeKey.displayName))"
        }
        return "Key: \(effectiveLiveKey.displayName)"
    }

    // MARK: - Section Pills Strip

    private func sectionPillsStrip(_ resolved: [ResolvedChartSection]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(resolved) { item in
                    let isActive = syncClient.activeSectionId == item.arrangementSection.id
                    let isEnqueued = syncClient.enqueuedSectionId == item.arrangementSection.id
                    let isNext = syncClient.nextSectionId == item.arrangementSection.id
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

    private func structuredChartScrollView(songId: UUID, groupedSections: [GroupedChartSection]) -> some View {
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
                                allGroups: groupedSections
                            )
                            columnStack(
                                groups: rightColumn,
                                columnIndex: 1,
                                songId: songId,
                                allGroups: groupedSections
                            )
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(groupedSections) { group in
                                sectionCard(group)
                                    .id(group.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .contentMargins(.vertical, 18, for: .scrollContent)
            .onAppear {
                if syncClient.isFollowingLive, let activeId = syncClient.activeSectionId {
                    DispatchQueue.main.async {
                        scrollToSection(activeId, groupedSections: groupedSections, proxy: proxy, animated: false)
                    }
                }
            }
            .onChange(of: syncClient.activeSectionId) { _, newId in
                guard syncClient.isFollowingLive, let newId else { return }
                scrollToSection(newId, groupedSections: groupedSections, proxy: proxy, animated: true)
            }
            .onChange(of: scrollProxyTarget) { _, target in
                guard let target else { return }
                scrollToSection(target, groupedSections: groupedSections, proxy: proxy, animated: true)
                scrollProxyTarget = nil
            }
        }
    }

    private func columnStack(
        groups: [GroupedChartSection],
        columnIndex: Int,
        songId: UUID,
        allGroups: [GroupedChartSection]
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(groups) { group in
                if isEditingInk {
                    sectionCard(group)
                        .id(group.id)
                } else {
                    sectionCard(group)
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

    private func sectionCard(_ group: GroupedChartSection) -> some View {
        let isActive = group.contains(arrangementSectionId: syncClient.activeSectionId)
        let isEnqueued = group.contains(arrangementSectionId: syncClient.enqueuedSectionId)
        let accent = Color(hex: group.primaryArrangementSection.colorHex) ?? .cyan

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(group.primaryArrangementSection.name.uppercased())
                    .font(.system(size: max(12, syncClient.settings.fontSize * 0.72), weight: .heavy))
                    .foregroundStyle(accent)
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
                    chartLineView(line)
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
    private func chartLineView(_ line: ChartLine) -> some View {
        let fontSize = syncClient.settings.fontSize
        let chordColor = syncClient.settings.darkStageTheme ? Color(red: 0.99, green: 0.78, blue: 0.28) : Color(red: 0.76, green: 0.38, blue: 0.02)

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
                        ChordFormatter.formatToken(
                            raw,
                            fromKey: chartBaseKey,
                            toKey: effectiveLiveKey,
                            capo: syncClient.settings.capo,
                            notation: syncClient.settings.notationMode,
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
                Picker("Notation", selection: $syncClient.settings.notationMode) {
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
                Picker("Auto-Link Flip", selection: $syncClient.settings.autoLinkLookaheadBeats) {
                    Text("On Beat 1").tag(0)
                    Text("1 Beat Early").tag(1)
                    Text("2 Beats Early").tag(2)
                }
            }
        }
        .frame(width: 320, height: 515)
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
            Text(String(format: "%03d.%d", clock.bar, clock.beat))
                .font(.subheadline.monospacedDigit().weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.cyan.opacity(0.2))
                .clipShape(Capsule())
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
    let formatChord: (String) -> String

    var body: some View {
        let chordGap = max(10, fontSize * 0.6)
        if !showLyrics {
            FlowWrapLayout(
                horizontalSpacing: max(14, fontSize * 0.8),
                verticalSpacing: 6
            ) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    if let chord = seg.chord, !chord.isEmpty {
                        Text(formatChord(chord))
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
                                    Text(formatChord(chord))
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
        var lastManualScrollId: UUID?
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
            pdfView.document = PDFDocument(data: pdfData)
            coordinator.loadedSongId = songId
            coordinator.loadedPDFByteCount = pdfData.count
            coordinator.lastScrolledArrangementSectionId = nil
            coordinator.lastManualScrollId = nil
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
    let songId: UUID
    let isEditingInk: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(songId: songId)
    }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.delegate = context.coordinator
        if let data = OfflineChartStore.shared.loadDrawingData(forSongId: songId),
           let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
        }
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if context.coordinator.songId != songId {
            context.coordinator.songId = songId
            if let data = OfflineChartStore.shared.loadDrawingData(forSongId: songId),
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
        var songId: UUID
        let toolPicker = PKToolPicker()

        init(songId: UUID) {
            self.songId = songId
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let data = canvasView.drawing.dataRepresentation()
            Task { @MainActor in
                OfflineChartStore.shared.saveDrawingData(data, forSongId: self.songId)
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
