import SwiftUI

/// Flacbox-style "Add songs": browse linked folders and Soranix's own folder inside the app,
/// tick songs, then ✓. Songs are linked where they are (no copies) and skip Apple's Files
/// picker, which won't hand back songs from another app's iCloud folder.
struct AddSongsView: View {
    /// Songs also go into this playlist; nil adds them to the library only.
    let playlistID: UUID?
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var ui: UIState
    @StateObject private var model = AddSongsModel()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if playlistID != nil {
                        NavigationLink { LibraryPickList() } label: { location("Library", "music.note.house.fill") }
                    }
                    ForEach(library.browseRoots) { root in
                        NavigationLink {
                            FolderList(root: root, url: root.url, title: root.name)
                        } label: { location(root.name, "folder.fill") }
                    }
                    NavigationLink {
                        FolderList(root: library.appRoot, url: library.appRoot.url, title: "Soranix")
                    } label: { location("Files in this application", "iphone") }
                    Button { linkFolder() } label: { location("Files on this iPhone", "folder.badge.plus") }
                } header: {
                    Text("Locations")
                } footer: {
                    Text(footer)
                }
            }
            .modifier(AddSongsToolbar())
        }
        .environmentObject(model)
        .preferredColorScheme(.dark)
        .tint(Skin.green)
        .onAppear {
            model.cancel = { ui.addSongs = nil }
            model.finish = { finish() }
        }
    }

    private var footer: String {
        var lines = [
            "Linked folders: songs in the folders you linked (e.g. Flacbox > Music). They play from there; nothing is copied.",
            "Files in this application: songs in On My iPhone > Soranix.",
            "Files on this iPhone: link another folder (once). Go into it and wait for Open.",
        ]
        if playlistID != nil { lines.insert("Library: songs already in Soranix.", at: 0) }
        if library.browseRoots.isEmpty { lines.insert("No folder linked yet: start with Files on this iPhone.", at: 0) }
        return lines.joined(separator: "\n\n")
    }

    private func location(_ name: String, _ icon: String) -> some View {
        Label(name, systemImage: icon).foregroundStyle(.primary)
    }

    private func linkFolder() {
        ui.addSongs = nil
        // Let this sheet close before Apple's picker opens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ui.importer = .folder }
    }

    private func finish() {
        let picks = model.picks
        let fromLibrary = model.trackIDs
        let target = playlistID
        ui.addSongs = nil
        Task { @MainActor in
            var ids = fromLibrary
            var roots: [Library.BrowseRoot] = []
            for p in picks where !roots.contains(p.root) { roots.append(p.root) }
            for root in roots {
                ids += await library.addBrowsed(picks.filter { $0.root == root }.map(\.url), root: root)
            }
            if let target {
                library.add(ids, to: target)
            } else {
                library.message = ids.count == 1 ? "Added 1 song" : "Added \(ids.count) songs"
            }
        }
    }
}

/// What's ticked across all folders while the sheet is open.
@MainActor
final class AddSongsModel: ObservableObject {
    struct Pick: Hashable {
        let url: URL
        let root: Library.BrowseRoot
    }

    @Published var picks: [Pick] = []
    @Published var trackIDs: [UUID] = []
    var cancel: () -> Void = {}
    var finish: () -> Void = {}

    var count: Int { picks.count + trackIDs.count }
    var nothingPicked: Bool { picks.isEmpty && trackIDs.isEmpty }

    func isPicked(_ url: URL) -> Bool { picks.contains { $0.url == url } }

    func toggle(_ url: URL, root: Library.BrowseRoot) {
        if let i = picks.firstIndex(where: { $0.url == url }) {
            picks.remove(at: i)
        } else {
            picks.append(Pick(url: url, root: root))
        }
    }

    /// Ticks every song shown, or unticks them if they're all ticked already.
    func toggleAll(_ urls: [URL], root: Library.BrowseRoot) {
        if urls.allSatisfy(isPicked) {
            picks.removeAll { urls.contains($0.url) }
        } else {
            for u in urls where !isPicked(u) { picks.append(Pick(url: u, root: root)) }
        }
    }

    func toggle(_ id: UUID) {
        if let i = trackIDs.firstIndex(of: id) { trackIDs.remove(at: i) } else { trackIDs.append(id) }
    }
}

/// ✕ and ✓ with "Add songs / N selected", on every screen of the sheet.
struct AddSongsToolbar: ViewModifier {
    @EnvironmentObject private var model: AddSongsModel

    func body(content: Content) -> some View {
        content
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { model.cancel() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Cancel")
                }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 0) {
                        Text("Add songs").font(.headline)
                        if !model.nothingPicked {
                            Text("\(model.count) selected").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { model.finish() } label: { Image(systemName: "checkmark") }
                        .disabled(model.nothingPicked)
                        .accessibilityLabel("Add")
                }
            }
    }
}

/// One folder: subfolders to open, songs to tick, Select all and Search.
struct FolderList: View {
    let root: Library.BrowseRoot
    let url: URL
    let title: String
    @EnvironmentObject private var model: AddSongsModel
    @State private var entries: [Library.BrowseEntry]?
    @State private var search = ""

    var body: some View {
        let shown = (entries ?? []).filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        let songs = shown.filter { !$0.isFolder }.map(\.url)
        List {
            if entries == nil {
                ProgressView().frame(maxWidth: .infinity)
            } else if shown.isEmpty {
                Text(search.isEmpty ? "No songs or folders here." : "No matches.").foregroundStyle(.secondary)
            }
            ForEach(shown) { e in
                if e.isFolder {
                    NavigationLink {
                        FolderList(root: root, url: e.url, title: e.name)
                    } label: {
                        Label(e.name, systemImage: "folder.fill").foregroundStyle(.primary)
                    }
                } else {
                    Button { model.toggle(e.url, root: root) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: model.isPicked(e.url) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(model.isPicked(e.url) ? Skin.green : .secondary)
                                .font(.title3)
                            Text((e.name as NSString).deletingPathExtension)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle(title)
        .modifier(AddSongsToolbar())
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button(songs.allSatisfy(model.isPicked) && !songs.isEmpty ? "Deselect all" : "Select all") {
                    model.toggleAll(songs, root: root)
                }
                .disabled(songs.isEmpty)
            }
        }
        .task {
            let folder = url
            entries = await Task.detached { Library.listFolder(folder) }.value
        }
    }
}

/// Library songs to tick (when adding to a playlist).
struct LibraryPickList: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var model: AddSongsModel
    @State private var search = ""

    var body: some View {
        let shown = library.sortedTracks.filter {
            search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.artist.localizedCaseInsensitiveContains(search)
        }
        List(shown) { t in
            Button { model.toggle(t.id) } label: {
                HStack(spacing: 10) {
                    Image(systemName: model.trackIDs.contains(t.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(model.trackIDs.contains(t.id) ? Skin.green : .secondary)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).foregroundStyle(.primary).lineLimit(1)
                        Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .searchable(text: $search)
        .navigationTitle("Library")
        .modifier(AddSongsToolbar())
    }
}
