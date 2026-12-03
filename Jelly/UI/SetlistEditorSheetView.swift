import SwiftUI
import JellyChartKit

struct SetlistEditorSheetView: View {
    @ObservedObject var libraryStore: LibraryStore
    let existingSetlist: LocalSetlist?
    let onSave: (LocalSetlist) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var items: [LocalSetlistItem]
    @State private var isSongPickerPresented: Bool = false
    @State private var exportURL: URL? = nil
    @State private var exportError: String? = nil

    private static let keyOptions = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    init(
        libraryStore: LibraryStore,
        existingSetlist: LocalSetlist?,
        onSave: @escaping (LocalSetlist) -> Void
    ) {
        self.libraryStore = libraryStore
        self.existingSetlist = existingSetlist
        self.onSave = onSave
        _name = State(initialValue: existingSetlist?.name ?? "")
        _items = State(initialValue: existingSetlist?.items ?? [])
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Set Name") {
                    TextField("e.g. Sunday Morning", text: $name)
                }

                Section("Songs (\(items.count))") {
                    if items.isEmpty {
                        Text("No songs added yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($items) { $item in
                            if let entry = libraryStore.song(withId: item.librarySongId) {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title)
                                            .font(.body.weight(.semibold))
                                        Text("\(JellySyncClient.formatBPM(item.overrideBpm ?? entry.bpm)) BPM")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Menu {
                                        Button("Original (\(entry.baseKey))") {
                                            item.overrideKey = nil
                                        }
                                        Divider()
                                        ForEach(Self.keyOptions, id: \.self) { keyName in
                                            let label = entry.baseKey.hasSuffix("m") ? "\(keyName)m" : keyName
                                            Button(label) {
                                                item.overrideKey = label
                                            }
                                        }
                                    } label: {
                                        Text("Key: \(item.overrideKey ?? entry.baseKey)")
                                            .font(.subheadline.weight(.semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Color.accentColor.opacity(0.14))
                                            .clipShape(Capsule())
                                    }
                                }
                            }
                        }
                        .onMove { source, destination in
                            items.move(fromOffsets: source, toOffset: destination)
                        }
                        .onDelete { offsets in
                            items.remove(atOffsets: offsets)
                        }
                    }

                    Button {
                        isSongPickerPresented = true
                    } label: {
                        Label("Add Songs from Library", systemImage: "plus.circle.fill")
                    }
                }

                if let existingSetlist, !items.isEmpty {
                    Section("Share") {
                        if let exportURL {
                            ShareLink(item: exportURL) {
                                Label("Share \(existingSetlist.name).jellyset", systemImage: "square.and.arrow.up")
                            }
                        } else {
                            Button {
                                do {
                                    var snapshot = existingSetlist
                                    snapshot.name = trimmedName.isEmpty ? existingSetlist.name : trimmedName
                                    snapshot.items = items
                                    exportURL = try libraryStore.exportJellySetFileURL(for: snapshot)
                                } catch {
                                    exportError = error.localizedDescription
                                }
                            } label: {
                                Label("Prepare .jellyset Export", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
            }
            .navigationTitle(existingSetlist == nil ? "New Set" : "Edit Set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let now = Date()
                        let result = LocalSetlist(
                            id: existingSetlist?.id ?? UUID(),
                            name: trimmedName,
                            createdAt: existingSetlist?.createdAt ?? now,
                            updatedAt: now,
                            items: items
                        )
                        onSave(result)
                        dismiss()
                    }
                    .disabled(trimmedName.isEmpty)
                }
                if !items.isEmpty {
                    ToolbarItem(placement: .bottomBar) {
                        EditButton()
                    }
                }
            }
            .sheet(isPresented: $isSongPickerPresented) {
                LibrarySongPickerSheet(libraryStore: libraryStore) { selectedIds in
                    for id in selectedIds {
                        items.append(LocalSetlistItem(librarySongId: id))
                    }
                    exportURL = nil
                }
            }
            .alert("Export Failed", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("OK", role: .cancel) { exportError = nil }
            } message: {
                Text(exportError ?? "")
            }
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct LibrarySongPickerSheet: View {
    @ObservedObject var libraryStore: LibraryStore
    let onAdd: ([UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedIds: Set<UUID> = []

    private var filteredSongs: [LibrarySongEntry] {
        let sorted = libraryStore.songs.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sorted }
        return sorted.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.artist.localizedCaseInsensitiveContains(q) ||
            $0.baseKey.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredSongs.isEmpty {
                    Text(libraryStore.songs.isEmpty
                         ? "Your Library is empty. Import charts or sync from PeanutButter first."
                         : "No matching charts.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredSongs) { entry in
                        Button {
                            if selectedIds.contains(entry.id) {
                                selectedIds.remove(entry.id)
                            } else {
                                selectedIds.insert(entry.id)
                            }
                        } label: {
                            HStack {
                                Image(systemName: selectedIds.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(entry.id) ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("Key \(entry.baseKey) • \(JellySyncClient.formatBPM(entry.bpm)) BPM")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search Library")
            .navigationTitle("Add Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add (\(selectedIds.count))") {
                        let ordered = filteredSongs.map(\.id).filter { selectedIds.contains($0) }
                        onAdd(ordered)
                        dismiss()
                    }
                    .disabled(selectedIds.isEmpty)
                }
            }
        }
    }
}
