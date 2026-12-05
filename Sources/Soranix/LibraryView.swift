import SwiftUI

/// Green-on-black list styling shared by every list in the app.
struct PlaylistRow: View {
    let number: Int?
    let text: String
    let duration: Double
    var isCurrent = false

    var body: some View {
        HStack(spacing: 6) {
            Text((number.map { "\($0). " } ?? "") + text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(formatTime(duration))
        }
        .font(Skin.mono(13))
        .foregroundStyle(isCurrent ? Color.white : Skin.green)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

extension View {
    func classicRow() -> some View {
        listRowBackground(Color.black)
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            .listRowSeparator(.hidden)
    }

    func classicList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .environment(\.defaultMinListRowHeight, 26)
            .lcd()
    }
}

/// Play Next / Add to Queue / Add to Playlist / Delete, for one song or a group.
struct TrackMenu: View {
    let ids: [UUID]
    var allowDelete = true
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var ui: UIState
    @Binding var confirmDelete: [UUID]?

    var body: some View {
        Button { player.playNext(ids) } label: { Label("Play Next", systemImage: "text.insert") }
        Button { player.enqueue(ids) } label: { Label("Add to Queue", systemImage: "text.append") }
        Button { ui.addToPlaylist = .init(trackIDs: ids) } label: { Label("Add to Playlist…", systemImage: "music.note.list") }
        if allowDelete {
            Button(role: .destructive) { confirmDelete = ids } label: { Label("Remove from Soranix", systemImage: "trash") }
        }
    }
}

struct LibraryView: View {
    enum Mode: String, CaseIterable {
        case songs = "SONGS", albums = "ALBUMS", artists = "ARTISTS"
    }

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @AppStorage("libraryMode") private var mode: Mode = .songs
    @State private var search = ""
    @State private var group: (title: String, tracks: [Track])?
    @EnvironmentObject private var ui: UIState
    @State private var confirmDelete: [UUID]?

    var body: some View {
        ClassicWindow(title: "Soranix Library") {
            VStack(spacing: 6) {
                if let group {
                    HStack {
                        Button("< BACK") { self.group = nil }.buttonStyle(.classic)
                        Text(group.title)
                            .font(Skin.mono(13, .bold))
                            .foregroundStyle(Skin.label)
                            .lineLimit(1)
                        Spacer()
                        Button("PLAY") { player.play(group.tracks) }.buttonStyle(.classic)
                    }
                    songList(group.tracks)
                } else {
                    header
                    content
                }
                footer
            }
            .padding(6)
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let ids = confirmDelete {
                    player.forget(Set(ids))
                    library.remove(Set(ids))
                    if let g = group {
                        let left = g.tracks.filter { !ids.contains($0.id) }
                        group = left.isEmpty ? nil : (g.title, left)
                    }
                }
                confirmDelete = nil
            }
        } message: {
            Text(deleteMessage)
        }
    }

    private var deleteTitle: String {
        let n = confirmDelete?.count ?? 0
        return n == 1 ? "Remove this song?" : "Remove \(n) songs?"
    }

    private var deleteMessage: String {
        let ids = confirmDelete ?? []
        if ids.allSatisfy({ library.isLinked($0) }) {
            return "Your files in Files aren't touched."
        }
        return "Linked songs stay in Files. Older copies Soranix made are deleted."
    }

    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                TextField("", text: $search, prompt: Text("Search").foregroundStyle(Skin.green.opacity(0.35)))
                    .font(Skin.mono(14))
                    .foregroundStyle(Skin.green)
                    .tint(Skin.green)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 6)
                    .frame(height: 30)
                    .lcd()
                Menu {
                    Button { ui.addSongs = .init(playlistID: nil) } label: {
                        Label("Add Songs", systemImage: "music.note")
                        Text("Browse your folders, no copies")
                    }
                    Button { ui.importer = .folder } label: {
                        Label("Link Music Folder", systemImage: "folder")
                        Text("Once. Go into the folder, wait for Open")
                    }
                    Button { ui.importer = .playlist } label: { Label("Playlist File (.m3u)", systemImage: "music.note.list") }
                } label: {
                    Text("+ ADD")
                }
                .menuStyle(.button)
                .buttonStyle(.classic)
            }
            HStack(spacing: 4) {
                ForEach(Mode.allCases, id: \.self) { m in
                    Button(m.rawValue) { mode = m }
                        .buttonStyle(.classic(lit: mode == m))
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var filtered: [Track] {
        let all = library.sortedTracks
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    @ViewBuilder private var content: some View {
        if library.tracks.isEmpty {
            emptyState
        } else {
            switch mode {
            case .songs:
                songList(filtered)
            case .albums:
                groupList(library.albums.map { ($0.name, $0.artist, $0.tracks) })
            case .artists:
                groupList(library.artists.map { ($0.name, "", $0.tracks) })
            }
        }
    }

    private func songList(_ tracks: [Track]) -> some View {
        List {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                PlaylistRow(number: nil, text: "\(t.artist) - \(t.title)", duration: t.duration,
                            isCurrent: player.current?.id == t.id)
                    .onTapGesture { player.play(tracks, startAt: i) }
                    .contextMenu { TrackMenu(ids: [t.id], confirmDelete: $confirmDelete) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { confirmDelete = [t.id] } label: { Label("Remove", systemImage: "trash") }
                        Button { player.enqueue([t.id]) } label: { Label("Queue", systemImage: "text.append") }
                            .tint(Skin.selection)
                    }
                    .classicRow()
            }
        }
        .classicList()
        .refreshable { await library.refresh() }
    }

    private func groupList(_ groups: [(String, String, [Track])]) -> some View {
        let q = search.trimmingCharacters(in: .whitespaces)
        let shown = q.isEmpty ? groups : groups.filter {
            $0.0.localizedCaseInsensitiveContains(q) || $0.1.localizedCaseInsensitiveContains(q)
        }
        return List {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, g in
                let (name, sub, tracks) = g
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(Skin.mono(13)).foregroundStyle(Skin.green).lineLimit(1)
                        if !sub.isEmpty {
                            Text(sub).font(Skin.mono(10)).foregroundStyle(Skin.green.opacity(0.6)).lineLimit(1)
                        }
                    }
                    Spacer()
                    Text("\(tracks.count)").font(Skin.mono(12)).foregroundStyle(Skin.green.opacity(0.7))
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture { group = (name, tracks) }
                .contextMenu {
                    Button { player.play(tracks) } label: { Label("Play", systemImage: "play.fill") }
                    TrackMenu(ids: tracks.map(\.id), confirmDelete: $confirmDelete)
                }
                .classicRow()
            }
        }
        .classicList()
        .refreshable { await library.refresh() }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("NO MUSIC YET")
                .font(Skin.mono(16, .bold))
                .foregroundStyle(Skin.green)
            Text("Tap + ADD > Link Music Folder once and pick the folder your music is in (e.g. iCloud Drive > Flacbox > Music, or a smaller one like R&B Weekly). Go into it and wait for Open.\n\nThen + ADD > Add Songs browses it right here. Songs play from where they are; nothing is copied.")
                .font(Skin.mono(12))
                .foregroundStyle(Skin.green.opacity(0.8))
                .multilineTextAlignment(.center)
            if library.importing { ProgressView().tint(Skin.green) }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lcd()
    }

    private var footer: some View {
        HStack {
            Text("\(library.tracks.count) SONGS")
            Button("FOLDERS") { ui.showFolders = true }
                .font(Skin.mono(10, .bold))
                .foregroundStyle(Skin.green)
            Spacer()
            if library.importing { ProgressView().controlSize(.mini).tint(Skin.green) }
            Text(BuildInfo.label)
        }
        .font(Skin.mono(10))
        .foregroundStyle(Skin.label)
    }
}

/// The current queue, Winamp playlist-editor style.
struct QueueView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var ui: UIState
    @State private var editing = false
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        ClassicWindow(title: "Soranix Playlist") {
            VStack(spacing: 6) {
                if player.queue.isEmpty {
                    Text("Queue is empty.\nPlay something from the Library.")
                        .font(Skin.mono(12))
                        .foregroundStyle(Skin.green.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .lcd()
                } else {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, id in
                                if let t = library.track(id) {
                                    PlaylistRow(number: i + 1, text: "\(t.artist) - \(t.title)", duration: t.duration,
                                                isCurrent: i == player.index)
                                        .onTapGesture { player.jump(to: i) }
                                        .classicRow()
                                        .id(i)
                                }
                            }
                            .onDelete { player.removeFromQueue(at: $0) }
                            .onMove { player.moveInQueue(from: $0, to: $1) }
                        }
                        .classicList()
                        .environment(\.editMode, .constant(editing ? .active : .inactive))
                        .onAppear { proxy.scrollTo(player.index, anchor: .center) }
                    }
                }
                HStack(spacing: 4) {
                    Button(editing ? "DONE" : "EDIT") { editing.toggle() }
                        .buttonStyle(.classic(lit: editing))
                    Button("SAVE") {
                        newName = ""
                        naming = true
                    }
                    .buttonStyle(.classic)
                    Button("CLEAR") { player.clearQueue() }.buttonStyle(.classic)
                    Spacer()
                    Text(totals)
                        .font(Skin.mono(10))
                        .foregroundStyle(Skin.green)
                        .padding(.horizontal, 4)
                        .frame(height: 20)
                        .lcd()
                }
                .disabled(player.queue.isEmpty)
            }
            .padding(6)
        }
        .alert("Save queue as playlist", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                library.createPlaylist(newName, tracks: player.queue)
                library.message = "Playlist saved"
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var totals: String {
        let total = player.queue.compactMap { library.track($0)?.duration }.reduce(0, +)
        return "\(formatTime(player.position))/\(formatTime(total))"
    }
}
