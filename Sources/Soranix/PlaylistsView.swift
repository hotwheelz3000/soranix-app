import SwiftUI

struct PlaylistsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var ui: UIState
    @State private var openID: UUID?
    @State private var naming = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var editing = false

    var body: some View {
        ClassicWindow(title: "Soranix Playlists") {
            VStack(spacing: 6) {
                if let id = openID, let index = library.playlists.firstIndex(where: { $0.id == id }) {
                    detail(index)
                } else {
                    list
                }
            }
            .padding(6)
        }
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") { library.createPlaylist(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Rename playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let id = openID, let i = library.playlists.firstIndex(where: { $0.id == id }) {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { library.playlists[i].name = name; library.save() }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                library.playlists.removeAll { $0.id == openID }
                library.save()
                openID = nil
            }
        } message: {
            Text("The songs stay in your library.")
        }
    }

    private var list: some View {
        VStack(spacing: 6) {
            if library.playlists.isEmpty {
                Text("No playlists yet.\nTap NEW, or long-press a song\nand choose Add to Playlist.")
                    .font(Skin.mono(12))
                    .foregroundStyle(Skin.green.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .lcd()
            } else {
                List {
                    ForEach(library.playlists) { p in
                        let tracks = library.tracks(in: p)
                        HStack {
                            Text(p.name).lineLimit(1)
                            Spacer()
                            Text("\(tracks.count)  \(formatTime(tracks.map(\.duration).reduce(0, +)))")
                        }
                        .font(Skin.mono(13))
                        .foregroundStyle(Skin.green)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                        .onTapGesture { openID = p.id }
                        .contextMenu {
                            Button { player.play(tracks) } label: { Label("Play", systemImage: "play.fill") }
                            Button { player.enqueue(tracks.map(\.id)) } label: { Label("Add to Queue", systemImage: "text.append") }
                        }
                        .classicRow()
                    }
                    .onMove { from, to in
                        library.playlists.move(fromOffsets: from, toOffset: to)
                        library.save()
                    }
                }
                .classicList()
            }
            HStack(spacing: 4) {
                Button("+ NEW") {
                    newName = ""
                    naming = true
                }
                .buttonStyle(.classic)
                Spacer()
            }
        }
    }

    private func detail(_ index: Int) -> some View {
        let playlist = library.playlists[index]
        let tracks = library.tracks(in: playlist)
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button("< BACK") {
                    openID = nil
                    editing = false
                }
                .buttonStyle(.classic)
                Text(playlist.name)
                    .font(Skin.mono(13, .bold))
                    .foregroundStyle(Skin.label)
                    .lineLimit(1)
                Spacer()
                Button("PLAY") { player.play(tracks) }.buttonStyle(.classic).disabled(tracks.isEmpty)
            }
            List {
                ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                    PlaylistRow(number: i + 1, text: "\(t.artist) - \(t.title)", duration: t.duration,
                                isCurrent: player.current?.id == t.id)
                        .onTapGesture { player.play(tracks, startAt: i) }
                        .classicRow()
                }
                .onDelete { offsets in
                    library.playlists[index].trackIDs = tracks.map(\.id)
                    library.playlists[index].trackIDs.remove(atOffsets: offsets)
                    library.save()
                }
                .onMove { from, to in
                    library.playlists[index].trackIDs = tracks.map(\.id)
                    library.playlists[index].trackIDs.move(fromOffsets: from, toOffset: to)
                    library.save()
                }
            }
            .classicList()
            .environment(\.editMode, .constant(editing ? .active : .inactive))
            .overlay {
                if tracks.isEmpty {
                    Text("Empty. Tap + SONGS, or long-press\nsongs in the Library.")
                        .font(Skin.mono(12))
                        .foregroundStyle(Skin.green.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
            }
            HStack(spacing: 4) {
                Button(editing ? "DONE" : "EDIT") { editing.toggle() }.buttonStyle(.classic(lit: editing))
                Button("RENAME") {
                    newName = playlist.name
                    renaming = true
                }
                .buttonStyle(.classic)
                Button("+ SONGS") { ui.addSongs = .init(playlistID: playlist.id) }
                    .buttonStyle(.classic)
                Button("SHUFFLE") {
                    guard !tracks.isEmpty else { return }
                    if !player.shuffle { player.toggleShuffle() }
                    player.play(tracks, startAt: Int.random(in: 0..<tracks.count))
                }
                .buttonStyle(.classic)
                Spacer()
                Button("DELETE") { confirmDelete = true }.buttonStyle(.classic)
            }
        }
    }
}

/// Sheet for "Add to Playlist…".
struct PlaylistPicker: View {
    let trackIDs: [UUID]
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        ZStack {
            Skin.desktop.ignoresSafeArea()
            ClassicWindow(title: "Add to Playlist") {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        TextField("", text: $newName, prompt: Text("New playlist name").foregroundStyle(Skin.green.opacity(0.35)))
                            .font(Skin.mono(14))
                            .foregroundStyle(Skin.green)
                            .tint(Skin.green)
                            .padding(.horizontal, 6)
                            .frame(height: 30)
                            .lcd()
                        Button("CREATE") {
                            library.createPlaylist(newName, tracks: trackIDs)
                            library.message = "Playlist created"
                            dismiss()
                        }
                        .buttonStyle(.classic)
                    }
                    List {
                        ForEach(library.playlists) { p in
                            HStack {
                                Text(p.name).lineLimit(1)
                                Spacer()
                                Text("\(p.trackIDs.count)")
                            }
                            .font(Skin.mono(14))
                            .foregroundStyle(Skin.green)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                library.add(trackIDs, to: p.id)
                                dismiss()
                            }
                            .classicRow()
                        }
                    }
                    .classicList()
                    Button("CANCEL") { dismiss() }.buttonStyle(.classic)
                }
                .padding(6)
            }
            .padding(10)
        }
    }
}

/// Linked folders: song counts, rescan, unlink.
struct FoldersView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var ui: UIState
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnlink: MusicLink?

    var body: some View {
        ZStack {
            Skin.desktop.ignoresSafeArea()
            ClassicWindow(title: "Linked Folders") {
                VStack(spacing: 6) {
                    let folders = library.links.filter(\.isFolder)
                    if folders.isEmpty {
                        Text("No linked folders.\nUse + ADD > Folder.")
                            .font(Skin.mono(12))
                            .foregroundStyle(Skin.green.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .lcd()
                    } else {
                        List {
                            ForEach(folders) { link in
                                HStack {
                                    Image(systemName: "folder.fill")
                                    Text(link.name).lineLimit(1)
                                    Spacer()
                                    Text("\(library.songCount(link))")
                                }
                                .font(Skin.mono(14))
                                .foregroundStyle(Skin.green)
                                .padding(.vertical, 6)
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) { confirmUnlink = link } label: { Label("Unlink", systemImage: "link") }
                                }
                                .contextMenu {
                                    Button(role: .destructive) { confirmUnlink = link } label: { Label("Unlink", systemImage: "link") }
                                }
                                .classicRow()
                            }
                        }
                        .classicList()
                        .refreshable { await library.refresh() }
                    }
                    Text("Songs play from these folders; nothing is copied. To add songs, save them into a folder here with Files or Share > Save to Files. They show up when Soranix opens or when you pull down.")
                        .font(Skin.mono(10))
                        .foregroundStyle(Skin.label)
                    HStack(spacing: 4) {
                        Button("+ FOLDER") {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(400))
                                ui.importer = .folder
                            }
                        }
                        .buttonStyle(.classic)
                        Button("RESCAN") { Task { await library.refresh() } }.buttonStyle(.classic)
                        Spacer()
                        Button("DONE") { dismiss() }.buttonStyle(.classic)
                    }
                }
                .padding(6)
            }
            .padding(10)
        }
        .confirmationDialog("Unlink \(confirmUnlink?.name ?? "")?",
                            isPresented: Binding(get: { confirmUnlink != nil }, set: { if !$0 { confirmUnlink = nil } }),
                            titleVisibility: .visible) {
            Button("Unlink", role: .destructive) {
                if let link = confirmUnlink {
                    let ids = Set(library.tracks.filter { $0.link == link.id }.map(\.id))
                    player.forget(ids)
                    library.unlink(link.id)
                }
                confirmUnlink = nil
            }
        } message: {
            Text("Its songs and playlists leave Soranix. The folder and files stay in Files.")
        }
    }
}
