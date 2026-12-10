import JellyChartKit
import SwiftUI

struct PracticeTransportBarView: View {
    @ObservedObject var syncClient: JellySyncClient
    @ObservedObject var engine: PracticeAudioEngine

    private var songSections: [ArrangementSectionRef] {
        syncClient.currentViewedSong?.sections ?? []
    }

    var body: some View {
        HStack(spacing: 10) {
            Button {
                let prev = syncClient.viewedSongIndex - 1
                if prev >= 0 { syncClient.selectSong(at: prev) }
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 36, height: 36)
                    .background(Color(white: 0.14))
                    .foregroundStyle(syncClient.viewedSongIndex > 0 ? .white : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.22), lineWidth: 1))
            }
            .disabled(syncClient.viewedSongIndex <= 0)

            Button {
                engine.togglePlayPause()
            } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.subheadline.weight(.black))
                    .frame(width: 44, height: 36)
                    .background(engine.isPlaying ? JellyTheme.pbGreen : JellyTheme.pbBlue)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            Button {
                let total = syncClient.setlist?.songs.count ?? 0
                let next = syncClient.viewedSongIndex + 1
                if next < total { syncClient.selectSong(at: next) }
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 36, height: 36)
                    .background(Color(white: 0.14))
                    .foregroundStyle(syncClient.viewedSongIndex + 1 < (syncClient.setlist?.songs.count ?? 0) ? .white : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(white: 0.22), lineWidth: 1))
            }
            .disabled(syncClient.viewedSongIndex + 1 >= (syncClient.setlist?.songs.count ?? 0))

            Button {
                engine.toggleLoopSection()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "repeat")
                    Text("Loop")
                }
                .font(.caption.weight(.black))
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(engine.isLoopingSection ? JellyTheme.pbAmber.opacity(0.20) : Color(white: 0.14))
                .foregroundStyle(engine.isLoopingSection ? JellyTheme.pbAmberText : .white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(engine.isLoopingSection ? JellyTheme.pbAmber.opacity(0.65) : Color(white: 0.22), lineWidth: 1)
                )
            }

            // Timeline scrub bar with section ticks (isolated observer so PracticeTransportBarView doesn't re-render at 30Hz)
            PracticeTransportScrubSection(
                playhead: engine.playhead,
                duration: engine.duration,
                sections: songSections,
                onSeek: { engine.seek(to: $0) }
            )

            Button {
                withAnimation(.easeInOut(duration: 0.20)) {
                    syncClient.isPracticeMixerOpen.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.vertical.3")
                    Text("Mixer")
                    Image(systemName: syncClient.isPracticeMixerOpen ? "chevron.down" : "chevron.up")
                        .font(.caption2.weight(.black))
                }
                .font(.caption.weight(.black))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(syncClient.isPracticeMixerOpen ? JellyTheme.pbBlue.opacity(0.22) : Color(white: 0.14))
                .foregroundStyle(syncClient.isPracticeMixerOpen ? JellyTheme.pbBlue : .white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(syncClient.isPracticeMixerOpen ? JellyTheme.pbBlue.opacity(0.7) : Color(white: 0.22), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
        .frame(maxWidth: .infinity)
        .background(Color(red: 0.063, green: 0.071, blue: 0.094))
        .overlay(alignment: .top) {
            Rectangle().fill(Color(white: 0.18)).frame(height: 1)
        }
    }

    private static func formatTime(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct PracticeTransportScrubSection: View {
    @ObservedObject var playhead: PracticePlayheadClock
    let duration: TimeInterval
    let sections: [ArrangementSectionRef]
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(formatTime(playhead.currentTime))
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 38, alignment: .trailing)

            PracticeScrubBar(
                currentTime: playhead.currentTime,
                duration: duration,
                sections: sections,
                onSeek: onSeek
            )

            Text(formatTime(duration))
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(.secondary)
                .frame(minWidth: 38, alignment: .leading)
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

private struct PracticeScrubBar: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    let sections: [ArrangementSectionRef]
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { geo in
            let safeDur = max(1.0, duration)
            let fraction = max(0.0, min(1.0, currentTime / safeDur))
            let width = max(1.0, geo.size.width)
            let thumbX = CGFloat(fraction) * width

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(white: 0.16))
                    .frame(height: 6)

                Capsule()
                    .fill(JellyTheme.pbBlue)
                    .frame(width: max(0, thumbX), height: 6)

                ForEach(Array(sections.dropFirst().enumerated()), id: \.offset) { _, sec in
                    if let start = sec.startTime {
                        let tickFrac = max(0, min(1, start / safeDur))
                        Rectangle()
                            .fill(Color.white.opacity(0.28))
                            .frame(width: 1.5, height: 8)
                            .offset(x: CGFloat(tickFrac) * width)
                    }
                }

                Circle()
                    .fill(Color.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                    .offset(x: max(0, min(width - 14, thumbX - 7)))
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let norm = max(0, min(1, value.location.x / width))
                        onSeek(Double(norm) * safeDur)
                    }
            )
        }
        .frame(height: 28)
    }
}

// MARK: - Full-Width PeanutButter-Faithful Mixer Drawer

struct PracticeMixerDrawerView: View {
    @ObservedObject var engine: PracticeAudioEngine
    let onHide: () -> Void

    private static let speedOptions: [Double] = [0.5, 0.65, 0.75, 0.85, 0.9, 1.0]

    var body: some View {
        VStack(spacing: 0) {
            // Drawer Header
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(white: 0.36))
                        .frame(width: 36, height: 4)
                    Text("PRACTICE MIXER — \(engine.stems.count) STEMS")
                        .font(.system(size: 10.5, weight: .heavy))
                        .tracking(0.6)
                        .foregroundStyle(Color(white: 0.60))
                }

                Spacer()

                // Playback Speed Selector (0.5x – 1.0x)
                let isModifiedSpeed = abs(engine.mixState.playbackSpeed - 1.0) > 0.01
                Menu {
                    ForEach(Self.speedOptions, id: \.self) { speed in
                        Button {
                            engine.setPlaybackSpeed(speed)
                        } label: {
                            HStack {
                                Text(Self.speedLabel(speed))
                                if abs(engine.mixState.playbackSpeed - speed) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Speed: \(Self.speedLabel(engine.mixState.playbackSpeed))")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(isModifiedSpeed ? JellyTheme.pbAmberText : Color(white: 0.85))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(isModifiedSpeed ? JellyTheme.pbAmber.opacity(0.16) : Color(white: 0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(isModifiedSpeed ? JellyTheme.pbAmber.opacity(0.65) : Color(white: 0.24), lineWidth: 1)
                    )
                }

                // Auto-Mix Preset Selector
                let isCustom = engine.mixState.autoMixPreset == .custom
                Menu {
                    ForEach(PracticeAutoMixPreset.selectablePresets) { preset in
                        Button {
                            engine.applyAutoMix(preset)
                        } label: {
                            HStack {
                                Text(preset.displayName)
                                if engine.mixState.autoMixPreset == preset {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Auto-Mix: \(engine.mixState.autoMixPreset.displayName)")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(isCustom ? Color(white: 0.85) : Color(red: 0.58, green: 0.77, blue: 0.99))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color(white: 0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(isCustom ? Color(white: 0.24) : JellyTheme.pbBlue.opacity(0.7), lineWidth: 1)
                    )
                }

                Button(action: onHide) {
                    HStack(spacing: 3) {
                        Text("Hide")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(white: 0.82))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(white: 0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(white: 0.24), lineWidth: 1))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(Color(white: 0.10))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color(white: 0.16)).frame(height: 1)
            }

            // Mixer Rack: Scrollable Stems (Click/Guide included, scrollbar hidden) + Pinned Master Right
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(engine.stems) { stem in
                            let mix = engine.mixState.stemsById[stem.id] ?? PracticeStemMixState(
                                volume: stem.descriptor.defaultVolume,
                                pan: stem.descriptor.defaultPan
                            )
                            PracticeChannelStripView(
                                stem: stem,
                                mix: mix,
                                isDimmed: engine.isStemEffectivelyDimmed(stem.id),
                                onToggleSolo: { engine.toggleStemSolo(stem.id) },
                                onToggleMute: { engine.toggleStemMute(stem.id) },
                                onChangeVolume: { vol, commit in engine.setStemVolume(stem.id, volume: vol, commit: commit) },
                                onChangePan: { pan, commit in engine.setStemPan(stem.id, pan: pan, commit: commit) }
                            )
                        }
                    }
                }

                Rectangle()
                    .fill(Color(white: 0.18))
                    .frame(width: 1)

                PracticeMasterChannelStripView(
                    volume: engine.mixState.masterVolume,
                    meter: engine.masterMeter,
                    onChangeVolume: { engine.setMasterVolume($0) }
                )
            }
            .padding(8)
            .background(Color(white: 0.07))
        }
        .frame(height: 410)
        .frame(maxWidth: .infinity)
        .background(Color(white: 0.08))
        .overlay(alignment: .top) {
            Rectangle().fill(Color(white: 0.20)).frame(height: 1)
        }
    }

    private static func speedLabel(_ speed: Double) -> String {
        if abs(speed - 1.0) < 0.01 { return "1.0x" }
        if abs((speed * 10).rounded() - speed * 10) < 0.01 {
            return String(format: "%.1fx", speed)
        }
        return String(format: "%.2fx", speed)
    }
}

// MARK: - PeanutButter-Style Channel Strip

private struct PracticeChannelStripView: View {
    let stem: PracticeAudioEngine.LoadedStem
    let mix: PracticeStemMixState
    let isDimmed: Bool
    let onToggleSolo: () -> Void
    let onToggleMute: () -> Void
    let onChangeVolume: (Float, Bool) -> Void
    let onChangePan: (Float, Bool) -> Void

    private let capHeight: CGFloat = 34
    private let capWidth: CGFloat = 42

    var body: some View {
        VStack(spacing: 6) {
            // 1. Circular 'S' Solo Button (Click & Guide are permanently solo-safe with amber ring)
            let isSoloSafe = stem.descriptor.isClick || stem.descriptor.isGuide
            Button(action: onToggleSolo) {
                ZStack {
                    Circle()
                        .fill(mix.isSoloed ? Color(red: 0.98, green: 0.72, blue: 0.12) : Color(white: 0.18))
                        .frame(width: 24, height: 24)
                    if isSoloSafe {
                        Circle()
                            .stroke(Color(red: 0.98, green: 0.72, blue: 0.12), lineWidth: 2.0)
                            .frame(width: 24, height: 24)
                    }
                    Text("S")
                        .font(.system(size: 11, weight: .black))
                        .foregroundStyle(mix.isSoloed ? Color.black : (isSoloSafe ? Color(red: 0.98, green: 0.72, blue: 0.12) : Color(white: 0.60)))
                }
            }

            // 2. Horizontal Pan Balance Control
            PracticePanBalanceView(
                pan: mix.pan,
                onChange: onChangePan
            )

            // 3. Fader Slot with Tick Marks, Flanking Stereo VU Meters & Sculpted Cap
            GeometryReader { geo in
                let slotHeight = max(60, geo.size.height)
                let travel = max(10, slotHeight - capHeight)
                let capCenterY = (1.0 - CGFloat(mix.volume)) * travel + (capHeight / 2)

                ZStack {
                    // Center groove
                    Rectangle()
                        .fill(Color(white: 0.06))
                        .frame(width: 3, height: slotHeight)

                    // Console dB tick marks (0 dB at 0.80)
                    VStack(spacing: 0) {
                        ForEach(0..<6, id: \.self) { idx in
                            if idx > 0 { Spacer(minLength: 0) }
                            HStack {
                                Rectangle()
                                    .fill(Color.white.opacity(idx == 1 ? 0.45 : 0.16))
                                    .frame(width: idx == 1 ? 9 : 6, height: idx == 1 ? 1.5 : 1)
                                Spacer()
                                Rectangle()
                                    .fill(Color.white.opacity(idx == 1 ? 0.45 : 0.16))
                                    .frame(width: idx == 1 ? 9 : 6, height: idx == 1 ? 1.5 : 1)
                            }
                        }
                    }
                    .padding(.vertical, capHeight / 2)
                    .padding(.horizontal, 4)

                    // Flanking Stereo VU Meters
                    PracticeStereoVUMeterPair(meter: stem.meter, isDimmed: isDimmed)
                        .frame(width: capWidth + 10, height: slotHeight)

                    // Sculpted Fader Cap (Cyan line on Click, White on others) — only draggable by the cap
                    ZStack {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(
                                LinearGradient(
                                    colors: [Color(white: 0.32), Color(white: 0.20), Color(white: 0.14)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: capWidth, height: capHeight)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(Color(white: 0.38), lineWidth: 0.7)
                            )
                            .shadow(color: .black.opacity(0.7), radius: 3, x: 0, y: 2)

                        Rectangle()
                            .fill(stem.descriptor.isClick ? Color(red: 0.25, green: 0.75, blue: 0.95) : Color.white)
                            .opacity(isDimmed ? 0.35 : 1.0)
                            .frame(width: capWidth - 6, height: 2)
                    }
                    .frame(width: capWidth + 8, height: capHeight + 8)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        onChangeVolume(stem.descriptor.defaultVolume, true)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("stemFaderSlot"))
                            .onChanged { value in
                                let clampedY = max(capHeight / 2, min(slotHeight - capHeight / 2, value.location.y))
                                let norm = Float(1.0 - (clampedY - capHeight / 2) / travel)
                                onChangeVolume(max(0, min(1, norm)), false)
                            }
                            .onEnded { value in
                                let clampedY = max(capHeight / 2, min(slotHeight - capHeight / 2, value.location.y))
                                let norm = Float(1.0 - (clampedY - capHeight / 2) / travel)
                                onChangeVolume(max(0, min(1, norm)), true)
                            }
                    )
                    .position(x: geo.size.width / 2, y: capCenterY)
                }
                .coordinateSpace(name: "stemFaderSlot")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 4. Track Name (Tap to Mute / Unmute — grayed out when muted, no strikethrough)
            Button(action: onToggleMute) {
                Text(stem.descriptor.displayName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(isDimmed ? Color(white: 0.38) : Color.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 6)
        .frame(width: 70)
        .frame(maxHeight: .infinity)
        .background(Color(white: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(white: 0.17), lineWidth: 1)
        )
    }
}

private struct PracticePanBalanceView: View {
    let pan: Float
    let onChange: (Float, Bool) -> Void

    @State private var dragStartPan: Float? = nil
    @State private var lastTapTime: TimeInterval = 0

    private let controlWidth: CGFloat = 54
    private let controlHeight: CGFloat = 14

    private var panText: String {
        if abs(pan) < 0.05 { return "C" }
        return pan < 0 ? "L\(Int(abs(pan) * 100))" : "R\(Int(pan * 100))"
    }

    var body: some View {
        let clamped = max(-1, min(1, pan))
        let isCentered = abs(clamped) < 0.05
        let thumbX = CGFloat((clamped + 1) / 2) * (controlWidth - 8) + 4
        let cyan = Color(red: 0.20, green: 0.80, blue: 0.95)

        ZStack {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(white: 0.12))
                .frame(width: controlWidth, height: controlHeight)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(isCentered ? Color(white: 0.22) : cyan.opacity(0.65), lineWidth: isCentered ? 0.8 : 1.0)
                )

            Rectangle()
                .fill(Color(white: 0.35))
                .frame(width: 1, height: controlHeight - 2)

            RoundedRectangle(cornerRadius: 1.5)
                .fill(isCentered ? Color(white: 0.85) : cyan)
                .frame(width: 6, height: controlHeight - 2)
                .position(x: thumbX, y: controlHeight / 2)

            Text(panText)
                .font(.system(size: 7, weight: .black, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.85))
                .allowsHitTesting(false)
        }
        .frame(width: controlWidth, height: controlHeight)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragStartPan == nil {
                        dragStartPan = pan
                    }
                    let start = dragStartPan ?? pan
                    var next = start + Float(value.translation.width / (controlWidth * 0.65))
                    if abs(next) < 0.06 { next = 0 }
                    onChange(max(-1, min(1, next)), false)
                }
                .onEnded { value in
                    let isTap = abs(value.translation.width) < 4
                    let start = dragStartPan ?? pan
                    dragStartPan = nil
                    if isTap {
                        let now = Date().timeIntervalSince1970
                        if now - lastTapTime < 0.35 {
                            lastTapTime = 0
                            onChange(0.0, true)
                        } else {
                            lastTapTime = now
                        }
                    } else {
                        var next = start + Float(value.translation.width / (controlWidth * 0.65))
                        if abs(next) < 0.06 { next = 0 }
                        onChange(max(-1, min(1, next)), true)
                    }
                }
        )
    }
}

private struct PracticeStereoVUMeterPair: View {
    let meter: PracticeStereoMeter
    let isDimmed: Bool

    fileprivate static let gradient = LinearGradient(
        stops: [
            .init(color: Color(red: 0.15, green: 0.85, blue: 0.35), location: 0.0),
            .init(color: Color(red: 0.95, green: 0.85, blue: 0.15), location: 0.75),
            .init(color: Color(red: 0.95, green: 0.25, blue: 0.15), location: 0.95)
        ],
        startPoint: .bottom,
        endPoint: .top
    )

    var body: some View {
        GeometryReader { geo in
            let barHeight = max(1.0, geo.size.height - 4.0)
            let barWidth: CGFloat = 3.5
            HStack(spacing: 0) {
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color(white: 0.08))
                    PracticeVUMeterChannelBar(meter: meter, isRightChannel: false, isDimmed: isDimmed, width: barWidth, height: barHeight)
                }
                .frame(width: barWidth, height: barHeight)

                Spacer(minLength: 0)

                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color(white: 0.08))
                    PracticeVUMeterChannelBar(meter: meter, isRightChannel: true, isDimmed: isDimmed, width: barWidth, height: barHeight)
                }
                .frame(width: barWidth, height: barHeight)
            }
            .padding(.top, 2.0)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .allowsHitTesting(false)
    }
}

private struct PracticeVUMeterChannelBar: View {
    @ObservedObject var meter: PracticeStereoMeter
    let isRightChannel: Bool
    let isDimmed: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let lvl = isDimmed ? 0.0 : CGFloat(max(0.0, min(1.0, isRightChannel ? meter.right : meter.left)))
        RoundedRectangle(cornerRadius: 1.5)
            .fill(PracticeStereoVUMeterPair.gradient)
            .frame(width: width, height: height)
            .opacity(lvl > 0.002 ? 1.0 : 0.0)
            .mask(alignment: .bottom) {
                Rectangle()
                    .frame(width: width, height: height)
                    .scaleEffect(x: 1.0, y: max(0.0001, lvl), anchor: .bottom)
            }
    }
}

// MARK: - Pinned Master Channel Strip (Matches MasterMixerControlView.swift)

private struct PracticeMasterChannelStripView: View {
    let volume: Float
    let meter: PracticeStereoMeter
    let onChangeVolume: (Float) -> Void

    private let capHeight: CGFloat = 34
    private let capWidth: CGFloat = 42

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { faderGeo in
                let slotHeight = max(60, faderGeo.size.height)
                let travel = max(10, slotHeight - capHeight)
                let capCenterY = (1.0 - CGFloat(volume)) * travel + (capHeight / 2)
                let slotWidth = capWidth + 18

                ZStack {
                    Rectangle()
                        .fill(Color(white: 0.06))
                        .frame(width: 3, height: slotHeight)

                    // Master dB Tick Marks (0 dB at 0.80)
                    VStack(spacing: 0) {
                        ForEach(0..<6, id: \.self) { idx in
                            if idx > 0 { Spacer(minLength: 0) }
                            HStack {
                                Rectangle()
                                    .fill(Color.white.opacity(idx == 1 ? 0.45 : 0.16))
                                    .frame(width: idx == 1 ? 9 : 6, height: idx == 1 ? 1.5 : 1)
                                Spacer()
                                Rectangle()
                                    .fill(Color.white.opacity(idx == 1 ? 0.45 : 0.16))
                                    .frame(width: idx == 1 ? 9 : 6, height: idx == 1 ? 1.5 : 1)
                            }
                        }
                    }
                    .padding(.vertical, capHeight / 2)
                    .padding(.horizontal, 4)

                    PracticeStereoVUMeterPair(meter: meter, isDimmed: false)
                        .frame(width: capWidth + 8, height: slotHeight)

                    // Sculpted Master Fader Cap (Dark metallic with white center line) — only draggable by the cap
                    ZStack {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(
                                LinearGradient(
                                    colors: [Color(white: 0.36), Color(white: 0.22), Color(white: 0.15)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: capWidth, height: capHeight)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(Color(white: 0.42), lineWidth: 0.7)
                            )
                            .shadow(color: .black.opacity(0.7), radius: 3, x: 0, y: 2)

                        Rectangle()
                            .fill(Color.white)
                            .frame(width: capWidth - 6, height: 2)
                    }
                    .frame(width: capWidth + 8, height: capHeight + 8)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        onChangeVolume(0.80)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("masterFaderSlot"))
                            .onChanged { value in
                                let clampedY = max(capHeight / 2, min(slotHeight - capHeight / 2, value.location.y))
                                let norm = Float(1.0 - (clampedY - capHeight / 2) / travel)
                                onChangeVolume(max(0, min(1, norm)))
                            }
                    )
                    .position(x: slotWidth / 2, y: capCenterY)
                }
                .coordinateSpace(name: "masterFaderSlot")
                .frame(width: slotWidth, height: slotHeight)
                .position(x: faderGeo.size.width / 2, y: slotHeight / 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text("Master")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(Color(white: 0.85))
                .frame(width: 76, height: 20)
        }
        .frame(width: 84)
        .frame(maxHeight: .infinity)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .background(Color(red: 0.09, green: 0.10, blue: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}
