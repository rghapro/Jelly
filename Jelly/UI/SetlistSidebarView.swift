import SwiftUI
import JellyChartKit

private enum SidebarTab: String, CaseIterable, Identifiable {
    case live = "Live"
    case sets = "Sets"
    case library = "Library"
    var id: String { rawValue }
}

private enum LibrarySortMode: String, CaseIterable, Identifiable {
    case title = "Title A–Z"
    case recentlyAdded = "Recently Added"
    case recentlyOpened = "Recently Opened"
    case key = "Key"
    var id: String { rawValue }
}

struct SetlistSidebarView: View {
    @ObservedObject var syncClient: JellySyncClient
    @ObservedObject var libraryStore: LibraryStore
    @ObservedObject var cloudSync: CloudFolderSyncManager
    let onOpenConnect: () -> Void
    let onImportOffline: () -> Void
    let onLinkCloudFolder: () -> Void

    @State private var selectedTab: SidebarTab = .live
    @State private var searchText: String = ""
    @State private var sortMode: LibrarySortMode = .title
    @State private var isClearCacheConfirmPresented: Bool = false
    @State private var editingSetlist: LocalSetlist? = nil
    @State private var isCreatingNewSet: Bool = false
    @State private var pendingSongIdForNewSet: UUID? = nil
    @State private var statusBanner: String? = nil

    var body: some View {
        VStack(spacing: 0) {
            Picker("Sidebar Tab", selection: $selectedTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)

            if let statusBanner {
                Text(statusBanner)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(Color.accentColor.opacity(0.85))
            }

            List {
                switch selectedTab {
                case .live:
                    liveTabContent
                case .sets:
                    setsTabContent
                case .library:
                    libraryTabContent
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background(JellyTheme.sidebarBackground(theme: syncClient.settings.stageTheme))
        .navigationTitle("Jelly")
        .sheet(isPresented: $isCreatingNewSet) {
            SetlistEditorSheetView(
                libraryStore: libraryStore,
                existingSetlist: pendingSongIdForNewSet.map { songId in
                    LocalSetlist(name: "", items: [LocalSetlistItem(librarySongId: songId)])
                }
            ) { created in
                let saved = libraryStore.createSetlist(name: created.name, songIds: [])
                var updated = saved
                updated.items = created.items
                libraryStore.updateSetlist(updated)
                pendingSongIdForNewSet = nil
                showBanner("Created \"\(updated.name)\"")
            }
        }
        .sheet(item: $editingSetlist) { setlist in
            SetlistEditorSheetView(
                libraryStore: libraryStore,
                existingSetlist: setlist
            ) { updated in
                libraryStore.updateSetlist(updated)
                if case .localSet(let openId) = syncClient.stageSource, openId == updated.id {
                    syncClient.openLocalSetlist(updated, initialIndex: syncClient.viewedSongIndex)
                }
                showBanner("Saved \"\(updated.name)\"")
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
    }

    // MARK: - Live Tab

    @ViewBuilder
    private var liveTabContent: some View {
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

            if syncClient.connectionState.isConnecting {
                Button(role: .destructive) {
                    syncClient.disconnect(clearReconnect: true)
                } label: {
                    Label("Stop Reconnecting", systemImage: "xmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                }
            } else if !syncClient.connectionState.isConnected && syncClient.canReconnectLastHost {
                Button {
                    syncClient.reconnectLastHost()
                } label: {
                    Label("Reconnect to \(syncClient.lastKnownHostLabel)", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(JellyTheme.pbBlue)
                }
            }

            if syncClient.connectionState.isConnected {
                Toggle("Follow Live", isOn: $syncClient.isFollowingLive)
                if !syncClient.isFollowingLive || syncClient.stageSource != .live {
                    Button {
                        syncClient.returnToLive()
                    } label: {
                        Label("Return to Live Song", systemImage: "bolt.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(JellyTheme.pbBlue)
                    }
                }
            }
            if activeLiveSetlist != nil {
                Toggle("Skip Songs Without Charts", isOn: $syncClient.settings.skipSongsWithoutCharts)
            }
        }

        if let setlist = activeLiveSetlist {
            let visibleEntries = Array(setlist.songs.enumerated()).filter { !$0.element.skipInCharts }
            Section(setlist.setlistName) {
                ForEach(Array(visibleEntries.enumerated()), id: \.element.element.id) { displayIdx, entry in
                    let idx = entry.offset
                    let song = entry.element
                    let theme = syncClient.settings.stageTheme
                    let isSelected = syncClient.stageSource == .live && idx == syncClient.viewedSongIndex
                    let isLivePlaying = syncClient.connectionState.isConnected && idx == syncClient.liveSongIndex
                    Button {
                        if syncClient.stageSource != .live {
                            syncClient.returnToLive()
                        }
                        syncClient.selectSong(at: idx)
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                if isLivePlaying {
                                    Circle()
                                        .fill(JellyTheme.pbBlue)
                                        .frame(width: 24, height: 24)
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                } else {
                                    Circle()
                                        .fill(isSelected ? JellyTheme.pbBlue.opacity(0.28) : JellyTheme.controlFill(theme: theme))
                                        .frame(width: 24, height: 24)
                                    Text("\(displayIdx + 1)")
                                        .font(.caption2.monospacedDigit().weight(.black))
                                        .foregroundStyle(isSelected ? JellyTheme.pbBlue : .secondary)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title)
                                    .font(.subheadline.weight(isSelected ? .heavy : .semibold))
                                    .foregroundStyle(syncClient.isSongSkipped(song) ? .secondary : .primary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(song.effectiveKey)
                                        .foregroundStyle(isSelected ? JellyTheme.pbBlue : .secondary)
                                    Text("•")
                                    Text("\(JellySyncClient.formatBPM(song.bpm)) BPM")
                                    if !syncClient.songHasChart(song) {
                                        Text("• No Chart")
                                            .foregroundStyle(JellyTheme.pbAmberText)
                                    }
                                }
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }

                            Spacer()
                        }
                        .padding(.vertical, 3)
                    }
                    .listRowBackground(
                        isSelected
                            ? JellyTheme.pbBlue.opacity(0.16)
                            : JellyTheme.cardBackground(theme: theme, isActive: false)
                    )
                    .contextMenu {
                        if syncClient.songHasChart(song) {
                            Button {
                                if syncClient.saveLiveSongToLibrary(song) != nil {
                                    showBanner("Saved \"\(song.title)\" to Library")
                                }
                            } label: {
                                Label("Save to Library", systemImage: "books.vertical")
                            }
                        }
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

            Section {
                Button {
                    if let saved = syncClient.saveLiveSetToLibrary() {
                        showBanner("Saved \"\(saved.name)\" to Sets")
                    } else {
                        showBanner("No charts available to save")
                    }
                } label: {
                    Label("Save Set to Library", systemImage: "folder.badge.plus")
                }

                if syncClient.connectionState.isConnected {
                    Button {
                        Task { await syncClient.downloadCurrentLiveSetForPractice() }
                    } label: {
                        Label("Download Set for Practice (LAN)", systemImage: "arrow.down.circle")
                            .foregroundStyle(.teal)
                    }
                    .disabled(syncClient.practiceDownloadState.isActive)

                    switch syncClient.practiceDownloadState {
                    case .preparing(let msg):
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(msg).font(.caption).foregroundStyle(.secondary)
                        }
                    case .downloading(let progress, let detail):
                        VStack(alignment: .leading, spacing: 4) {
                            ProgressView(value: progress)
                                .tint(.teal)
                            Text(detail).font(.caption2).foregroundStyle(.secondary)
                        }
                    case .completed(let msg):
                        Text(msg).font(.caption).foregroundStyle(.teal)
                    case .failed(let msg):
                        Text(msg).font(.caption).foregroundStyle(.red)
                    case .idle:
                        EmptyView()
                    }
                }

                if !syncClient.connectionState.isConnected {
                    Button(role: .destructive) {
                        isClearCacheConfirmPresented = true
                    } label: {
                        Label("Clear Cached Charts", systemImage: "trash")
                    }
                }
            }
        } else {
            Section("Setlist") {
                Text("No live setlist loaded yet. Connect to PeanutButter or browse your Library & Sets.")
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
                Label("Import .jellypractice / .jellyset…", systemImage: "square.and.arrow.down")
            }
        }
    }

    // MARK: - Sets Tab

    @ViewBuilder
    private var setsTabContent: some View {
        Section {
            if !cloudSync.isLinked {
                Button(action: onLinkCloudFolder) {
                    Label("Link iCloud / Files Folder…", systemImage: "folder.badge.gearshape")
                        .font(.subheadline.weight(.semibold))
                }
                Button(action: onImportOffline) {
                    Label("Import .jellypractice / .jellyset…", systemImage: "square.and.arrow.down")
                        .font(.subheadline)
                }
                Text("Link iCloud Drive / OneDrive to sync upcoming sets automatically, or open any .jellyset in the Google Drive app → Share → Jelly.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "icloud.fill")
                        .foregroundStyle(.cyan)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cloudSync.linkedFolderName ?? "Cloud Folder")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if cloudSync.isSyncing {
                            Text("Syncing…")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else if let syncedAt = cloudSync.lastSyncedAt {
                            Text("Synced \(syncedAt.formatted(.relative(presentation: .named)))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Ready to sync")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if cloudSync.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            Task { await cloudSync.syncNow() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                    }
                    Menu {
                        Button("Switch Folder…", action: onLinkCloudFolder)
                        Button("Unlink Folder", role: .destructive) {
                            cloudSync.unlinkFolder()
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }

                if let err = cloudSync.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if cloudSync.cloudSetlists.isEmpty {
                    Text("No synced sets found in Jelly/ yet. Run 'Sync Charts to Jelly Folder' in PeanutButter.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(cloudSync.cloudSetlists) { cloudSet in
                        let isOpenCloudSet: Bool = {
                            if case .cloudSet(let id) = syncClient.stageSource { return id == cloudSet.setlistId }
                            return false
                        }()
                        Button {
                            Task {
                                do {
                                    try await syncClient.openCloudSetlist(cloudSet, initialIndex: 0)
                                } catch {
                                    showBanner("Cloud load failed: \(error.localizedDescription)")
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cloudSet.setlistName)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("\(cloudSet.songCount) songs • \(cloudSet.chartedSongCount) charts • \(cloudSet.updatedAt.formatted(.relative(presentation: .named)))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isOpenCloudSet ? Color.accentColor.opacity(0.14) : nil)
                        .contextMenu {
                            Button {
                                Task {
                                    do {
                                        let saved = try await syncClient.saveCloudSetCopyToMySets(cloudSet)
                                        showBanner("Saved copy \"\(saved.name)\" to My Sets")
                                    } catch {
                                        showBanner("Save failed: \(error.localizedDescription)")
                                    }
                                }
                            } label: {
                                Label("Save Copy to My Sets", systemImage: "folder.badge.plus")
                            }
                        }

                        if isOpenCloudSet, let openSet = syncClient.setlist {
                            let visibleEntries = Array(openSet.songs.enumerated()).filter { !$0.element.skipInCharts }
                            ForEach(Array(visibleEntries.enumerated()), id: \.element.element.id) { displayIdx, entry in
                                let idx = entry.offset
                                let song = entry.element
                                let isSelected = syncClient.viewedSongIndex == idx
                                Button {
                                    syncClient.selectCloudSetSong(setlistId: cloudSet.setlistId, at: idx)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text("\(displayIdx + 1)")
                                            .font(.caption.monospacedDigit().weight(.bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(song.title)
                                                .font(.body.weight(isSelected ? .bold : .regular))
                                                .foregroundStyle(.primary)
                                            Text("Key \(song.effectiveKey) • \(JellySyncClient.formatBPM(song.bpm)) BPM")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .listRowBackground(isSelected ? Color.accentColor.opacity(0.22) : nil)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Cloud Sets")
        }

        Section {
            Button {
                pendingSongIdForNewSet = nil
                isCreatingNewSet = true
            } label: {
                Label("New Set", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }
        }

        if libraryStore.setlists.isEmpty {
            Section("My Sets") {
                Text("No custom sets yet. Tap New Set or import a .jellyset file.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            ForEach(libraryStore.setlists) { localSet in
                let isOpenSet: Bool = {
                    if case .localSet(let id) = syncClient.stageSource { return id == localSet.id }
                    return false
                }()
                Section {
                    HStack {
                        Button {
                            syncClient.openLocalSetlist(localSet, initialIndex: 0)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(localSet.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    if syncClient.practiceStore.hasPracticeAudio(forSetlistId: localSet.id) {
                                        Text("PRACTICE")
                                            .font(.caption2.weight(.black))
                                            .foregroundStyle(.teal)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.teal.opacity(0.16))
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                    }
                                }
                                let usage = syncClient.practiceStore.hasPracticeAudio(forSetlistId: localSet.id)
                                    ? " • \(syncClient.practiceStore.formattedDiskUsage(forSetlistId: localSet.id))"
                                    : ""
                                Text("\(localSet.items.count) \(localSet.items.count == 1 ? "song" : "songs")\(usage)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            editingSetlist = localSet
                        } label: {
                            Image(systemName: "pencil.circle")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(isOpenSet ? Color.accentColor.opacity(0.14) : nil)
                    .contextMenu {
                        if syncClient.practiceStore.hasPracticeAudio(forSetlistId: localSet.id) {
                            Button(role: .destructive) {
                                if syncClient.activePracticeSetlistId == localSet.id {
                                    syncClient.practiceEngine.stopAndUnload()
                                    syncClient.isPracticeMixerOpen = false
                                }
                                syncClient.practiceStore.deletePracticeAudio(forSetlistId: localSet.id)
                                showBanner("Cleared Practice Audio for \"\(localSet.name)\"")
                            } label: {
                                Label("Clear Practice Audio", systemImage: "waveform.slash")
                            }
                        }
                        Button(role: .destructive) {
                            if syncClient.activePracticeSetlistId == localSet.id {
                                syncClient.practiceEngine.stopAndUnload()
                                syncClient.isPracticeMixerOpen = false
                            }
                            syncClient.practiceStore.deletePracticeAudio(forSetlistId: localSet.id)
                            libraryStore.deleteSetlist(localSet.id)
                        } label: {
                            Label("Delete Set", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            if syncClient.activePracticeSetlistId == localSet.id {
                                syncClient.practiceEngine.stopAndUnload()
                                syncClient.isPracticeMixerOpen = false
                            }
                            syncClient.practiceStore.deletePracticeAudio(forSetlistId: localSet.id)
                            libraryStore.deleteSetlist(localSet.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }

                    if isOpenSet {
                        let practiceManifest = syncClient.practiceStore.hasPracticeAudio(forSetlistId: localSet.id)
                            ? syncClient.practiceStore.manifest(forSetlistId: localSet.id)
                            : nil
                        ForEach(Array(localSet.items.enumerated()), id: \.element.id) { idx, item in
                            if let entry = libraryStore.song(withId: item.librarySongId) {
                                let isSelected = syncClient.viewedSongIndex == idx
                                let practiceSong = practiceManifest?.songManifest(for: entry.id)
                                    ?? practiceManifest?.songs.first(where: { $0.title.caseInsensitiveCompare(entry.title) == .orderedSame })
                                let itemKey = item.overrideKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                                let manifestKey = practiceSong?.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                                let displayKey = (itemKey?.isEmpty == false)
                                    ? itemKey!
                                    : ((manifestKey?.isEmpty == false) ? manifestKey! : entry.baseKey)
                                let displayBpm: Double = {
                                    if let ob = item.overrideBpm, ob > 0 { return ob }
                                    if let mb = practiceSong?.bpm, mb > 0 { return mb }
                                    return entry.bpm
                                }()
                                Button {
                                    syncClient.openLocalSetlist(localSet, initialIndex: idx)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text("\(idx + 1)")
                                            .font(.caption.monospacedDigit().weight(.bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.body.weight(isSelected ? .bold : .regular))
                                                .foregroundStyle(.primary)
                                            Text("Key \(displayKey) • \(JellySyncClient.formatBPM(displayBpm)) BPM")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .listRowBackground(isSelected ? Color.accentColor.opacity(0.22) : nil)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Library Tab

    @ViewBuilder
    private var libraryTabContent: some View {
        Section {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search title, artist, or key", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Picker("Sort", selection: $sortMode) {
                    ForEach(LibrarySortMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                Spacer()
                Button(action: onImportOffline) {
                    Label("Import", systemImage: "square.and.arrow.down")
                        .font(.subheadline)
                }
                .buttonStyle(.borderless)
            }
        }

        let filtered = filteredLibrarySongs
        if filtered.isEmpty {
            Section("Charts") {
                Text(libraryStore.songs.isEmpty
                     ? "No saved charts yet. Connect to PeanutButter or tap Import to add ChordPro, PDF, or .jellyset files."
                     : "No charts match \"\(searchText)\".")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Section("Charts (\(filtered.count))") {
                ForEach(filtered) { entry in
                    let isOpen: Bool = {
                        if case .librarySong(let id) = syncClient.stageSource { return id == entry.id }
                        return false
                    }()
                    Button {
                        syncClient.openLibrarySong(entry)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.body.weight(isOpen ? .bold : .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    if !entry.artist.isEmpty {
                                        Text(entry.artist)
                                        Text("•")
                                    }
                                    Text("Key \(entry.baseKey)")
                                    Text("•")
                                    Text("\(JellySyncClient.formatBPM(entry.bpm)) BPM")
                                    if entry.hasPdf {
                                        Text("• PDF")
                                            .foregroundStyle(.orange)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                    .listRowBackground(isOpen ? Color.accentColor.opacity(0.18) : nil)
                    .contextMenu {
                        Menu {
                            ForEach(libraryStore.setlists) { localSet in
                                Button(localSet.name) {
                                    libraryStore.addSong(entry.id, to: localSet.id)
                                    showBanner("Added to \"\(localSet.name)\"")
                                }
                            }
                            if !libraryStore.setlists.isEmpty {
                                Divider()
                            }
                            Button {
                                pendingSongIdForNewSet = entry.id
                                isCreatingNewSet = true
                            } label: {
                                Label("New Set…", systemImage: "plus")
                            }
                        } label: {
                            Label("Add to Set", systemImage: "text.badge.plus")
                        }

                        Button(role: .destructive) {
                            libraryStore.deleteSong(entry.id)
                        } label: {
                            Label("Delete from Library", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            libraryStore.deleteSong(entry.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var activeLiveSetlist: ChartSetlistResponse? {
        if syncClient.stageSource == .live {
            return syncClient.setlist
        }
        return syncClient.liveSessionSetlist
    }

    private var filteredLibrarySongs: [LibrarySongEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty ? libraryStore.songs : libraryStore.songs.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.baseKey.localizedCaseInsensitiveContains(q)
        }
        switch sortMode {
        case .title:
            return base.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .recentlyAdded:
            return base.sorted { $0.dateAdded > $1.dateAdded }
        case .recentlyOpened:
            return base.sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
        case .key:
            return base.sorted {
                if $0.baseKey != $1.baseKey {
                    return $0.baseKey.localizedCaseInsensitiveCompare($1.baseKey) == .orderedAscending
                }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    private func showBanner(_ text: String) {
        statusBanner = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if statusBanner == text {
                statusBanner = nil
            }
        }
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
