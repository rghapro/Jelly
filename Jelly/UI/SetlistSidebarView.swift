import SwiftUI
import JellyChartKit

struct SetlistSidebarView: View {
    @ObservedObject var syncClient: JellySyncClient
    let onOpenConnect: () -> Void
    let onImportOffline: () -> Void

    var body: some View {
        List {
            Section {
                Button(action: onOpenConnect) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(syncClient.connectionState.statusLabel)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Tap to connect or switch PeanutButter host")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)

                if syncClient.connectionState.isConnected {
                    Toggle("Follow Live", isOn: $syncClient.isFollowingLive)
                    if !syncClient.isFollowingLive {
                        Button {
                            syncClient.returnToLive()
                        } label: {
                            Label("Return to Live Song", systemImage: "bolt.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.cyan)
                        }
                    }
                }
                if syncClient.setlist != nil {
                    Toggle("Skip Songs Without Charts", isOn: $syncClient.settings.skipSongsWithoutCharts)
                }
            }

            if let setlist = syncClient.setlist {
                let visibleEntries = Array(setlist.songs.enumerated()).filter { !$0.element.skipInCharts }
                Section(setlist.setlistName) {
                    ForEach(Array(visibleEntries.enumerated()), id: \.element.element.id) { displayIdx, entry in
                        let idx = entry.offset
                        let song = entry.element
                        Button {
                            syncClient.selectSong(at: idx)
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(displayIdx + 1)")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.body.weight(idx == syncClient.viewedSongIndex ? .bold : .regular))
                                        .foregroundStyle(syncClient.isSongSkipped(song) ? .secondary : .primary)
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        Text("Key \(song.effectiveKey)")
                                        Text("•")
                                        Text("\(JellySyncClient.formatBPM(song.bpm)) BPM")
                                        if !syncClient.songHasChart(song) {
                                            Text("• No Chart")
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if syncClient.connectionState.isConnected && idx == syncClient.liveSongIndex {
                                    Image(systemName: "play.circle.fill")
                                        .foregroundStyle(.cyan)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listRowBackground(idx == syncClient.viewedSongIndex ? Color.accentColor.opacity(0.18) : nil)
                        .contextMenu {
                            Button {
                                syncClient.toggleLocalSkip(for: song.songId)
                            } label: {
                                Label(
                                    syncClient.settings.locallySkippedSongIds.contains(song.songId)
                                        ? "Include in Auto-Follow"
                                        : "Skip in Auto-Follow",
                                    systemImage: syncClient.settings.locallySkippedSongIds.contains(song.songId)
                                        ? "eye"
                                        : "forward.end"
                                )
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                syncClient.toggleLocalSkip(for: song.songId)
                            } label: {
                                Label(
                                    syncClient.settings.locallySkippedSongIds.contains(song.songId) ? "Include" : "Skip",
                                    systemImage: syncClient.settings.locallySkippedSongIds.contains(song.songId) ? "eye" : "forward.end"
                                )
                            }
                            .tint(syncClient.settings.locallySkippedSongIds.contains(song.songId) ? .blue : .orange)
                        }
                    }
                }
            } else {
                Section("Setlist") {
                    Text("No setlist loaded yet. Connect to PeanutButter or import a .jellyset / ChordPro file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button {
                        syncClient.loadDemoChart()
                    } label: {
                        Label("Load Demo Chart", systemImage: "music.note")
                    }
                }
            }

            Section {
                Button(action: onImportOffline) {
                    Label("Import Offline (.jellyset / ChordPro)...", systemImage: "square.and.arrow.down")
                }
            }
        }
        .navigationTitle("Jelly")
    }

    private var statusColor: Color {
        switch syncClient.connectionState {
        case .connected: return .green
        case .connecting: return .orange
        case .authRequired: return .yellow
        case .error: return .red
        case .disconnected: return .gray
        }
    }
}
