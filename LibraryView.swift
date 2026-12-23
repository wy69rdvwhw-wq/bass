import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @AppStorage("sort") private var sort: SortMode = .newest
    @State private var query = ""
    @State private var importing = false
    @State private var editing: Track?
    @State private var deleting: Track?

    private var shown: [Track] {
        sort.sort(query.isEmpty ? library.tracks : library.tracks.filter { $0.matches(query) })
    }

    var body: some View {
        let list = shown
        NavigationStack {
            List {
                if library.tracks.isEmpty {
                    Text(library.busy ? "Loading..." : "No songs yet. Tap + to add files or a whole folder.")
                        .foregroundStyle(.secondary)
                } else {
                    Button {
                        if let first = list.randomElement() {
                            player.shuffle = true
                            player.play(first, in: list)
                        }
                    } label: {
                        Label("Shuffle \(list.count) songs", systemImage: "shuffle")
                    }
                }
                ForEach(list) { track in
                    row(track)
                        .contentShape(Rectangle())
                        .onTapGesture { player.play(track, in: list) }
                        .contextMenu {
                            Button { player.playNext(track) } label: {
                                Label("Play next", systemImage: "text.insert")
                            }
                            Button { editing = track } label: { Label("Edit info", systemImage: "pencil") }
                            Button(role: .destructive) { deleting = track } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) { deleting = track }
                        }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Songs")
            .searchable(text: $query, prompt: "Title, artist, album")
            .refreshable { await library.refresh() }
            .toolbar {
                Menu {
                    Picker("Sort by", selection: $sort) {
                        ForEach(SortMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                Button { importing = true } label: { Image(systemName: "plus") }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .folder],
                          allowsMultipleSelection: true) { result in
                if let urls = try? result.get() {
                    Task { await library.importFiles(urls) }
                }
            }
            .sheet(item: $editing) { EditTrackView(track: $0) }
            .alert("Delete song?", isPresented: Binding(get: { deleting != nil },
                                                        set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { track in
                Button("Delete", role: .destructive) {
                    player.remove(track)
                    library.delete(track)
                }
                Button("Cancel", role: .cancel) {}
            } message: { track in
                Text("\(track.title) will be removed from BassLab.")
            }
            .safeAreaInset(edge: .bottom) { MiniPlayer() }
        }
    }

    private func row(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Artwork(track: track, size: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .lineLimit(1)
                    .foregroundStyle(player.current == track ? Color.purple : Color.primary)
                Text("\(track.artist) · \(track.album)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(timeText(track.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

struct EditTrackView: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    @State var track: Track

    var body: some View {
        NavigationStack {
            Form {
                Section("Title") { TextField("Title", text: $track.title) }
                Section("Artist") { TextField("Artist", text: $track.artist) }
                Section("Album") { TextField("Album", text: $track.album) }
                Section("File") { Text(track.path).font(.caption) }
            }
            .navigationTitle("Edit info")
            .toolbar {
                Button("Save") {
                    library.update(track)
                    dismiss()
                }
            }
        }
    }
}
