import AVFoundation
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct Track: Codable, Identifiable, Hashable {
    var id: UUID
    /// Linked folder or file this song plays from; nil for a copy inside Soranix.
    var link: UUID?
    /// Copies: path relative to Documents. Linked: path inside the linked folder
    /// (empty for a single linked file).
    var path: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var hasArtwork: Bool
    var added: Date
    /// Added from the file name only (iCloud song not downloaded yet).
    var needsTags: Bool?
}

struct Playlist: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var trackIDs: [UUID]
    /// Set for playlists that mirror a linked folder ("<link id>/<subfolder>").
    var folderKey: String?
}

/// A folder (or single file) in Files that Soranix plays from directly, kept with
/// a bookmark so access survives app restarts.
struct MusicLink: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var bookmark: Data
    var isFolder: Bool
    /// Songs the user removed from Soranix; rescans skip them.
    var hidden: [String] = []
}

private struct LibraryFile: Codable {
    var tracks: [Track]
    var playlists: [Playlist]
    var links: [MusicLink]?
}

/// Songs live in Documents/Music (visible in the Files app under "On My iPhone >
/// Soranix"). Tags, playlists and cover art live in Application Support.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published private(set) var importing = false
    @Published private(set) var links: [MusicLink] = []
    /// Shown while an import or rescan runs ("Adding 23/98…").
    @Published private(set) var progress: String?
    @Published var message: String?

    nonisolated static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "caf", "alac", "mp4"]

    let documents: URL
    let musicFolder: URL
    private let supportFolder: URL
    private let artworkFolder: URL
    private let dbURL: URL
    private var byID: [UUID: Track] = [:]
    private var scanning = false
    /// Resolved, security-scoped URLs of linked folders/files (kept open while the app runs).
    private var linkRoots: [UUID: URL] = [:]
    private var artCache = NSCache<NSUUID, UIImage>()

    init() {
        let fm = FileManager.default
        documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        musicFolder = documents.appendingPathComponent("Music", isDirectory: true)
        supportFolder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Soranix", isDirectory: true)
        artworkFolder = supportFolder.appendingPathComponent("Artwork", isDirectory: true)
        dbURL = supportFolder.appendingPathComponent("library.json")
        for dir in [musicFolder, supportFolder, artworkFolder] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        load()
    }

    // MARK: lookup

    func track(_ id: UUID) -> Track? { byID[id] }

    func url(for track: Track) -> URL {
        guard let link = track.link else { return documents.appendingPathComponent(track.path) }
        guard let root = linkRoots[link] else { return documents.appendingPathComponent("missing/" + track.path) }
        return track.path.isEmpty ? root : root.appendingPathComponent(track.path)
    }

    func fileName(_ track: Track) -> String { url(for: track).lastPathComponent }

    func isLinked(_ id: UUID) -> Bool { byID[id]?.link != nil }

    func songCount(_ link: MusicLink) -> Int { tracks.filter { $0.link == link.id }.count }

    func artwork(for track: Track) -> UIImage? {
        guard track.hasArtwork else { return nil }
        if let img = artCache.object(forKey: track.id as NSUUID) { return img }
        let url = artworkFolder.appendingPathComponent(track.id.uuidString + ".jpg")
        guard let img = UIImage(contentsOfFile: url.path) else { return nil }
        artCache.setObject(img, forKey: track.id as NSUUID)
        return img
    }

    var sortedTracks: [Track] {
        tracks.sorted(by: Self.artistOrder)
    }

    var albums: [(name: String, artist: String, tracks: [Track])] {
        let groups = Dictionary(grouping: tracks) { $0.album }
        return groups.map { key, value in
            let sorted = value.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            return (key, sorted.first?.artist ?? "", sorted)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var artists: [(name: String, tracks: [Track])] {
        let groups = Dictionary(grouping: tracks) { $0.artist }
        return groups.map { key, value in
            (key, value.sorted(by: Self.artistOrder))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Artist, then album, then file name (keeps "01 ...", "02 ..." in order).
    static func artistOrder(_ a: Track, _ b: Track) -> Bool {
        if a.artist != b.artist { return a.artist.localizedCaseInsensitiveCompare(b.artist) == .orderedAscending }
        if a.album != b.album { return a.album.localizedCaseInsensitiveCompare(b.album) == .orderedAscending }
        return a.path.localizedStandardCompare(b.path) == .orderedAscending
    }

    // MARK: saving

    private func load() {
        guard let data = try? Data(contentsOf: dbURL),
              let file = try? JSONDecoder().decode(LibraryFile.self, from: data) else { return }
        tracks = file.tracks
        playlists = file.playlists
        links = file.links ?? []
        for link in links { resolve(link) }
        reindex()
    }

    func save() {
        let file = LibraryFile(tracks: tracks, playlists: playlists, links: links)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: dbURL, options: .atomic)
        }
    }

    private func reindex() {
        byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
    }

    // MARK: importing

    /// Adds picked songs, folders and .m3u playlists. Songs and folders are linked where
    /// they are (no copies); files iOS already handed to the app (Inbox) are kept inside.
    func importItems(_ urls: [URL]) async {
        guard !urls.isEmpty, !importing else { return }
        importing = true
        defer {
            importing = false
            progress = nil
        }
        var notes: [String] = []
        var lists: [URL] = []
        var songs: [URL] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? url.hasDirectoryPath
            if isDir {
                if let link = makeLink(for: url, isFolder: true) {
                    notes.append(await sync(link, announce: true))
                }
            } else if Self.playlistExtensions.contains(url.pathExtension.lowercased()) {
                lists.append(url)
                continue
            } else if Self.audioExtensions.contains(url.pathExtension.lowercased()) {
                songs.append(url)
                continue
            }
            if scoped, !isDir { url.stopAccessingSecurityScopedResource() }
        }
        var added = 0
        var failed: [String] = []
        for (i, url) in songs.enumerated() {
            if songs.count > 1 { progress = "Adding \(i + 1)/\(songs.count)…" }
            if await addSingle(url) { added += 1 } else { failed.append(url.lastPathComponent) }
        }
        if added > 0 { notes.insert(added == 1 ? "Added 1 song" : "Added \(added) songs", at: 0) }
        for list in lists {
            notes.append(await importPlaylist(list))
            list.stopAccessingSecurityScopedResource()
        }
        reindex()
        save()
        if let first = failed.first {
            let more = failed.count > 1 ? " (+\(failed.count - 1) more)" : ""
            notes.append("Couldn't read \(first)\(more)")
        }
        message = notes.isEmpty ? "No audio files found" : notes.joined(separator: "\n")
    }

    /// One song: linked in place, or moved in if iOS already copied it into the app.
    private func addSingle(_ url: URL) async -> Bool {
        if isInsideApp(url) {
            // Already in Soranix's own folder: just add it.
            let docs = documents.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            if url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(docs) {
                return await addTrack(at: url) != nil
            }
            let dest = uniqueDestination(for: url.lastPathComponent)
            guard (try? FileManager.default.moveItem(at: url, to: dest)) != nil else { return false }
            return await addTrack(at: dest) != nil
        }
        var made = makeLink(for: url, isFolder: false)
        if made == nil {
            // Some iCloud files can't be bookmarked until they're on the phone.
            await ensureLocal(url)
            made = makeLink(for: url, isFolder: false)
        }
        guard let link = made else { return false }
        if tracks.contains(where: { $0.link == link.id }) { return true }
        if let copy = localCopy(matching: url) {
            convert(copy, to: link.id, path: "")
            return true
        }
        // Not downloaded: add it now by file name; it downloads and gets its tags on first play.
        if Self.isCloudOnly(url) {
            addPlaceholder(at: url, link: link.id, path: "")
            return true
        }
        if await addTrack(at: url, link: link.id, path: "") != nil { return true }
        dropLink(link.id)
        return false
    }

    private func isInsideApp(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.resolvingSymlinksInPath().path
        return path.hasPrefix(home + "/")
    }

    // MARK: links

    /// Makes (or reuses) a bookmark for a picked folder or file. Call while it's being accessed.
    private func makeLink(for url: URL, isFolder: Bool) -> MusicLink? {
        let path = url.standardizedFileURL.path
        if let existing = links.first(where: { linkRoots[$0.id]?.standardizedFileURL.path == path }) {
            return existing
        }
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return nil
        }
        let link = MusicLink(id: UUID(), name: url.lastPathComponent, bookmark: data, isFolder: isFolder)
        links.append(link)
        linkRoots[link.id] = url
        save()
        return link
    }

    private func resolve(_ link: MusicLink) {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: link.bookmark, options: [], relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return }
        _ = url.startAccessingSecurityScopedResource()
        linkRoots[link.id] = url
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
           let i = links.firstIndex(where: { $0.id == link.id }) {
            links[i].bookmark = fresh
        }
    }

    private func dropLink(_ id: UUID) {
        linkRoots[id]?.stopAccessingSecurityScopedResource()
        linkRoots[id] = nil
        links.removeAll { $0.id == id }
    }

    /// Unlinks a folder: its songs and folder playlists leave Soranix; the files stay in Files.
    func unlink(_ id: UUID) {
        let ids = Set(tracks.filter { $0.link == id }.map(\.id))
        playlists.removeAll { $0.folderKey?.hasPrefix(id.uuidString) == true }
        remove(ids, deleteFiles: false, rememberHidden: false)
        dropLink(id)
        save()
    }

    /// Rescans a linked folder: adds new songs, drops ones that are gone, and updates
    /// one playlist per folder that holds songs. Returns a line for the toast.
    @discardableResult
    func sync(_ link: MusicLink, announce: Bool) async -> String {
        guard link.isFolder, let root = linkRoots[link.id] else { return "\(link.name): can't open folder" }
        if announce { progress = "Scanning \(link.name)…" }
        // Walk the folder off the main thread so the screen (and the picker) never freezes.
        guard let items = await Task.detached(operation: { Self.scan(root) }).value else {
            return "\(link.name): folder not found"
        }
        var known: [String: UUID] = [:]
        for t in tracks where t.link == link.id { known[t.path] = t.id }
        // Earlier copies by file name, to switch them over to the original.
        var copies: [String: [UUID]] = [:]
        for t in tracks where t.link == nil {
            copies[(t.path as NSString).lastPathComponent.lowercased(), default: []].append(t.id)
        }
        let hidden = Set(links.first(where: { $0.id == link.id })?.hidden ?? [])
        var seen = Set<String>()
        var byFolder: [String: [UUID]] = [:]
        var fresh: [Track] = []
        var added = 0
        var converted = 0
        for (n, item) in items.enumerated() {
            if n % 200 == 199 { await Task.yield() }
            let path = item.path
            if hidden.contains(path) { continue }
            seen.insert(path)
            let dir = (path as NSString).deletingLastPathComponent
            if let id = known[path] {
                byFolder[dir, default: []].append(id)
                continue
            }
            let name = item.url.lastPathComponent.lowercased()
            if let copy = copies[name]?.first(where: { id in
                guard let size = item.size, let t = byID[id] else { return true }
                return (try? url(for: t).resourceValues(forKeys: [.fileSizeKey]).fileSize) == size
            }) {
                convert(copy, to: link.id, path: path)
                copies[name]?.removeAll { $0 == copy }
                converted += 1
                byFolder[dir, default: []].append(copy)
                continue
            }
            // Added instantly from the file name; real tags are read right after (or on first play).
            let guess = Self.nameTags(item.url)
            let t = Track(id: UUID(), link: link.id, path: path, title: guess.title,
                          artist: guess.artist ?? "Unknown Artist", album: "Unknown Album",
                          duration: 0, hasArtwork: false, added: Date(), needsTags: true)
            fresh.append(t)
            known[path] = t.id
            byFolder[dir, default: []].append(t.id)
            added += 1
        }
        if !fresh.isEmpty {
            tracks.append(contentsOf: fresh)
            for t in fresh { byID[t.id] = t }
        }
        // Songs whose files are gone from the folder.
        let gone = Set(tracks.filter { $0.link == link.id && !seen.contains($0.path) }.map(\.id))
        if !gone.isEmpty { remove(gone, deleteFiles: false, rememberHidden: false) }

        // One playlist per folder, in file order.
        var made = 0
        for (dir, ids) in byFolder where !ids.isEmpty {
            let key = link.id.uuidString + "/" + dir
            let name = dir.isEmpty ? link.name : (dir as NSString).lastPathComponent
            if let i = playlists.firstIndex(where: { $0.folderKey == key }) {
                // Keep the user's order; drop songs that left, add new ones at the end.
                let current = playlists[i].trackIDs
                if Set(current) != Set(ids) {
                    let keep = current.filter { ids.contains($0) }
                    playlists[i].trackIDs = keep + ids.filter { !keep.contains($0) }
                }
            } else if let i = playlists.firstIndex(where: { $0.folderKey == nil && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                playlists[i].trackIDs = ids
                playlists[i].folderKey = key
                made += 1
            } else {
                playlists.append(Playlist(id: UUID(), name: name, trackIDs: ids, folderKey: key))
                made += 1
            }
        }
        let liveKeys = Set(byFolder.keys.map { link.id.uuidString + "/" + $0 })
        playlists.removeAll { $0.folderKey?.hasPrefix(link.id.uuidString + "/") == true && !liveKeys.contains($0.folderKey ?? "") }
        reindex()
        save()
        if added > 0 { startFillingTags() }
        guard announce || added > 0 || !gone.isEmpty else { return "" }
        var parts = ["\(link.name): \(seen.count) songs linked"]
        if converted > 0 { parts.append("\(converted) copies freed") }
        if made > 0 { parts.append(made == 1 ? "1 playlist" : "\(made) playlists") }
        return parts.joined(separator: ", ")
    }

    private struct ScanItem: Sendable {
        let url: URL
        let path: String
        let size: Int?
    }

    /// Lists the audio files under a linked folder (runs off the main thread).
    nonisolated private static func scan(_ root: URL) -> [ScanItem]? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        let rootPath = root.standardizedFileURL.path
        return audioFiles(in: root).map { file in
            let p = file.standardizedFileURL.path
            let path = p.hasPrefix(rootPath + "/") ? String(p.dropFirst(rootPath.count + 1)) : file.lastPathComponent
            let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            return ScanItem(url: file, path: path, size: size ?? nil)
        }
    }

    private var filling = false

    /// Reads real tags for songs added by file name, in the background, skipping ones
    /// that aren't downloaded (those are read when they first play).
    private func startFillingTags() {
        guard !filling else { return }
        filling = true
        Task { @MainActor in
            defer {
                filling = false
                if progress?.hasPrefix("Reading") == true { progress = nil }
                save()
            }
            let pending = tracks.filter { $0.needsTags == true }.map { ($0.id, url(for: $0)) }
            var done = 0
            for (id, fileURL) in pending {
                done += 1
                let cloud = await Task.detached { Self.isCloudOnly(fileURL) }.value
                if cloud { continue }
                if pending.count > 5, !importing { progress = "Reading tags \(done)/\(pending.count)…" }
                await fillTags(id, saveNow: false)
                if done % 25 == 0 { save() }
            }
        }
    }

    private func rel(_ file: URL, _ rootPath: String) -> String {
        let p = file.standardizedFileURL.path
        return p.hasPrefix(rootPath + "/") ? String(p.dropFirst(rootPath.count + 1)) : file.lastPathComponent
    }

    /// A song Soranix copied in earlier with the same file name and size.
    private func localCopy(matching src: URL) -> UUID? {
        let name = src.lastPathComponent.lowercased()
        let srcSize = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        for t in tracks where t.link == nil && (t.path as NSString).lastPathComponent.lowercased() == name {
            let size = try? url(for: t).resourceValues(forKeys: [.fileSizeKey]).fileSize
            if srcSize == nil || size == srcSize { return t.id }
        }
        return nil
    }

    /// Points an earlier copy at the original file and deletes the copy (playlists keep it).
    private func convert(_ id: UUID, to link: UUID, path: String) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        let old = url(for: tracks[i])
        tracks[i].link = link
        tracks[i].path = path
        byID[id] = tracks[i]
        try? FileManager.default.removeItem(at: old)
    }

    /// Downloads an iCloud file that isn't on the phone yet (no-op if it is).
    func ensureLocal(_ url: URL) async {
        if !Self.isCloudOnly(url) { return }
        await Task.detached {
            var err: NSError?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &err) { _ in }
        }.value
    }

    /// Runs when the app opens and on pull-to-refresh.
    func refresh() async {
        guard !importing, !scanning else { return }
        scanning = true
        defer {
            scanning = false
            progress = nil
        }
        await scanDocuments()
        var notes: [String] = []
        for link in links where link.isFolder {
            let note = await sync(link, announce: false)
            if !note.isEmpty { notes.append(note) }
        }
        if !notes.isEmpty { message = notes.joined(separator: "\n") }
    }

    // MARK: Add Songs browser (Flacbox style: browse in the app, no Files picker)

    /// A folder the Add Songs screen can browse: a linked folder, or Soranix's own folder.
    struct BrowseRoot: Identifiable, Hashable {
        let id: String
        let name: String
        let url: URL
        /// nil for Soranix's own folder (On My iPhone > Soranix).
        let link: UUID?
    }

    struct BrowseEntry: Identifiable, Hashable, Sendable {
        let url: URL
        let name: String
        let isFolder: Bool
        var id: String { url.path }
    }

    var browseRoots: [BrowseRoot] {
        links.filter(\.isFolder).compactMap { l in
            linkRoots[l.id].map { BrowseRoot(id: l.id.uuidString, name: l.name, url: $0, link: l.id) }
        }
    }

    var appRoot: BrowseRoot { BrowseRoot(id: "app", name: "Files in this application", url: documents, link: nil) }

    /// Folders and songs directly inside `url`, folders first. iCloud songs that aren't
    /// downloaded (".Song.mp3.icloud") are listed by their real name.
    nonisolated static func listFolder(_ url: URL) -> [BrowseEntry] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: []) else { return [] }
        var out: [BrowseEntry] = []
        for item in items {
            var name = item.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                if audioExtensions.contains((name as NSString).pathExtension.lowercased()) {
                    out.append(BrowseEntry(url: item.deletingLastPathComponent().appendingPathComponent(name), name: name, isFolder: false))
                }
                continue
            }
            if name.hasPrefix(".") || name == "Inbox" { continue }
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                out.append(BrowseEntry(url: item, name: name, isFolder: true))
            } else if audioExtensions.contains(item.pathExtension.lowercased()) {
                out.append(BrowseEntry(url: item, name: name, isFolder: false))
            }
        }
        return out.sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Adds browsed songs where they are (no copies) and returns their ids in the order picked.
    /// iCloud songs not on the phone are added by file name and download on first play.
    func addBrowsed(_ urls: [URL], root: BrowseRoot) async -> [UUID] {
        var ids: [UUID] = []
        let rootPath = root.url.standardizedFileURL.path
        for (i, u) in urls.enumerated() {
            if urls.count > 5 { progress = "Adding \(i + 1)/\(urls.count)…" }
            guard let link = root.link else {
                if let id = await addTrack(at: u) { ids.append(id) }
                continue
            }
            let path = rel(u, rootPath)
            // Picked again after being removed: stop hiding it from rescans.
            if let li = links.firstIndex(where: { $0.id == link }) { links[li].hidden.removeAll { $0 == path } }
            if let t = tracks.first(where: { $0.link == link && $0.path == path }) {
                ids.append(t.id)
            } else if Self.isCloudOnly(u) {
                ids.append(addPlaceholder(at: u, link: link, path: path))
            } else if let id = await addTrack(at: u, link: link, path: path) {
                ids.append(id)
            }
        }
        progress = nil
        reindex()
        save()
        return ids
    }

    // MARK: M3U playlists (e.g. exported from Flacbox)

    nonisolated static let playlistExtensions: Set<String> = ["m3u", "m3u8"]

    private struct M3UEntry {
        var path: String
        var artist: String?
        var title: String?
    }

    /// Makes (or refreshes) a playlist named after the .m3u file, using songs already in
    /// the library. Returns a one-line result for the toast.
    private func importPlaylist(_ url: URL) async -> String {
        let local = isInsideApp(url)
        let name = url.deletingPathExtension().lastPathComponent
        let data: Data?
        if local {
            data = try? Data(contentsOf: url)
        } else {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try? await Task.detached { try Self.coordinatedCopy(from: url, to: tmp) }.value
            data = try? Data(contentsOf: tmp)
            try? FileManager.default.removeItem(at: tmp)
        }
        guard let data,
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return "Couldn't read \(url.lastPathComponent)"
        }
        let entries = Self.parseM3U(text)
        guard !entries.isEmpty else { return "\(name): no songs listed" }

        // Lookup tables: file name, "artist - title", and title alone (if unique).
        func key(_ s: String) -> String {
            s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var byFile: [String: UUID] = [:]
        var byArtistTitle: [String: UUID] = [:]
        var byTitle: [String: UUID] = [:]
        var titleCount: [String: Int] = [:]
        for t in tracks {
            let file = fileName(t)
            byFile[key(file)] = t.id
            byFile[key((file as NSString).deletingPathExtension)] = byFile[key((file as NSString).deletingPathExtension)] ?? t.id
            byArtistTitle[key(t.artist) + "\u{1}" + key(t.title)] = t.id
            byTitle[key(t.title)] = t.id
            titleCount[key(t.title), default: 0] += 1
        }
        var ids: [UUID] = []
        for e in entries {
            let file = Self.fileName(fromM3UPath: e.path)
            if let id = byFile[key(file)] ?? byFile[key((file as NSString).deletingPathExtension)] {
                ids.append(id)
            } else if let a = e.artist, let t = e.title, let id = byArtistTitle[key(a) + "\u{1}" + key(t)] {
                ids.append(id)
            } else if let t = e.title, titleCount[key(t)] == 1, let id = byTitle[key(t)] {
                ids.append(id)
            }
        }
        guard !ids.isEmpty else {
            return "\(name): none of its \(entries.count) songs are in Soranix yet"
        }
        if let i = playlists.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            playlists[i].trackIDs = ids
            save()
        } else {
            createPlaylist(name, tracks: ids)
        }
        return "\(name): \(ids.count) of \(entries.count) songs found"
    }

    private static func parseM3U(_ text: String) -> [M3UEntry] {
        var out: [M3UEntry] = []
        var artist: String?
        var title: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            if line.isEmpty { continue }
            if line.uppercased().hasPrefix("#EXTINF") {
                // #EXTINF:123,Artist - Title
                let info = line.split(separator: ",", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                if let r = info.range(of: " - ") {
                    artist = String(info[..<r.lowerBound])
                    title = String(info[r.upperBound...])
                } else {
                    artist = nil
                    title = info.nilIfEmpty
                }
            } else if line.hasPrefix("#") {
                continue
            } else {
                out.append(M3UEntry(path: line, artist: artist, title: title))
                artist = nil
                title = nil
            }
        }
        return out
    }

    private static func fileName(fromM3UPath path: String) -> String {
        if let u = URL(string: path), u.scheme != nil { return u.lastPathComponent }
        let decoded = path.removingPercentEncoding ?? path
        return (decoded.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
    }

    /// Copies a file, downloading it from iCloud first if needed (blocks; run off the main thread).
    nonisolated private static func coordinatedCopy(from src: URL, to dest: URL) throws {
        var coordError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: src, options: [], error: &coordError) { readURL in
            do {
                try FileManager.default.copyItem(at: readURL, to: dest)
            } catch {
                copyError = error
            }
        }
        if let coordError { throw coordError }
        if let copyError { throw copyError }
    }

    /// Picks up audio files dropped into the app's folder with the Files app or Finder.
    private func scanDocuments() async {
        let known = Set(tracks.filter { $0.link == nil }.map(\.path))
        var added = 0
        for url in Self.audioFiles(in: documents) {
            let rel = relativePath(url)
            if known.contains(rel) || rel.hasPrefix("Inbox/") { continue }
            if await addTrack(at: url) != nil { added += 1 }
        }
        // Forget songs whose files were removed outside the app.
        let missing = tracks.filter { $0.link == nil && !FileManager.default.fileExists(atPath: url(for: $0).path) }
        if !missing.isEmpty { remove(Set(missing.map(\.id)), deleteFiles: false, rememberHidden: false) }
        finishImport(added: added)
    }

    private func finishImport(added: Int) {
        if added > 0 {
            reindex()
            save()
            message = added == 1 ? "Added 1 song" : "Added \(added) songs"
        }
    }

    nonisolated private static func audioFiles(in url: URL) -> [URL] { files(in: url, matching: audioExtensions) }

    nonisolated private static func files(in url: URL, matching extensions: Set<String>) -> [URL] {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        // A missing path is usually an iCloud file not downloaded yet; the copy fetches it.
        if !exists || !isDir.boolValue {
            return extensions.contains(url.pathExtension.lowercased()) ? [url] : []
        }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return [] }
        var out: [URL] = []
        for case var file as URL in walker {
            var name = file.lastPathComponent
            // iCloud files not downloaded yet show up as ".Song.mp3.icloud".
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                name = String(name.dropFirst().dropLast(".icloud".count))
                file = file.deletingLastPathComponent().appendingPathComponent(name)
            } else if name.hasPrefix(".") {
                continue
            }
            if extensions.contains(file.pathExtension.lowercased()) { out.append(file) }
        }
        return out.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private func uniqueDestination(for name: String) -> URL {
        var dest = musicFolder.appendingPathComponent(name)
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = musicFolder.appendingPathComponent("\(base) \(n).\(ext)")
            n += 1
        }
        return dest
    }

    private func relativePath(_ url: URL) -> String {
        let full = url.standardizedFileURL.resolvingSymlinksInPath().path
        let root = documents.standardizedFileURL.resolvingSymlinksInPath().path
        if full.hasPrefix(root + "/") { return String(full.dropFirst(root.count + 1)) }
        return url.lastPathComponent
    }

    private struct Tags {
        var title: String
        var artist: String
        var album: String
        var seconds: Double
        var art: UIImage?
    }

    /// Title/artist/album from the file name alone ("Artist - Title.mp3").
    private static func nameTags(_ url: URL) -> (title: String, artist: String?) {
        let fileName = url.deletingPathExtension().lastPathComponent
        let parts = fileName.components(separatedBy: " - ")
        if parts.count >= 2 { return (parts.dropFirst().joined(separator: " - "), parts[0]) }
        return (fileName, nil)
    }

    private func readTags(_ url: URL) async -> Tags? {
        let asset = AVURLAsset(url: url)
        var seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        if !seconds.isFinite || seconds <= 0, let f = try? AVAudioFile(forReading: url) {
            // Tags unreadable: measure the audio itself.
            seconds = Double(f.length) / f.fileFormat.sampleRate
        }
        guard seconds.isFinite, seconds > 0 else { return nil }
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first else { return nil }
            let value = try? await item.load(.stringValue)
            return value?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        var title = await text(.commonIdentifierTitle)
        var artist = await text(.commonIdentifierArtist)
        let album = await text(.commonIdentifierAlbumName)
        if title == nil {
            let guess = Self.nameTags(url)
            title = guess.title
            if artist == nil { artist = guess.artist }
        }
        var art: UIImage?
        if let artItem = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await artItem.load(.dataValue),
           let image = UIImage(data: data) {
            art = Self.thumbnail(image)
        }
        return Tags(title: title ?? url.lastPathComponent, artist: artist ?? "Unknown Artist",
                    album: album ?? "Unknown Album", seconds: seconds, art: art)
    }

    private func saveArt(_ image: UIImage?, for id: UUID) -> Bool {
        guard let jpeg = image?.jpegData(compressionQuality: 0.85) else { return false }
        artCache.removeObject(forKey: id as NSUUID)
        return (try? jpeg.write(to: artworkFolder.appendingPathComponent(id.uuidString + ".jpg"))) != nil
    }

    @discardableResult
    private func addTrack(at url: URL, link: UUID? = nil, path: String? = nil) async -> UUID? {
        let rel = path ?? relativePath(url)
        if let existing = tracks.first(where: { $0.link == link && $0.path == rel }) { return existing.id }
        guard let tags = await readTags(url) else { return nil }
        let id = UUID()
        let hasArt = saveArt(tags.art, for: id)
        let track = Track(id: id, link: link, path: rel, title: tags.title, artist: tags.artist, album: tags.album,
                          duration: tags.seconds, hasArtwork: hasArt, added: Date())
        tracks.append(track)
        byID[id] = track
        return id
    }

    /// A linked iCloud song that isn't downloaded: added right away from its file name;
    /// tags, art and length are read the first time it plays.
    @discardableResult
    private func addPlaceholder(at url: URL, link: UUID, path: String) -> UUID {
        if let existing = tracks.first(where: { $0.link == link && $0.path == path }) { return existing.id }
        let guess = Self.nameTags(url)
        let id = UUID()
        let track = Track(id: id, link: link, path: path, title: guess.title, artist: guess.artist ?? "Unknown Artist",
                          album: "Unknown Album", duration: 0, hasArtwork: false, added: Date(), needsTags: true)
        tracks.append(track)
        byID[id] = track
        return id
    }

    /// Fills in tags for a song added from its file name (call once it's downloaded).
    func fillTags(_ id: UUID, saveNow: Bool = true) async {
        guard let t = byID[id], t.needsTags == true, let tags = await readTags(url(for: t)),
              let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        tracks[i].title = tags.title
        tracks[i].artist = tags.artist
        tracks[i].album = tags.album
        tracks[i].duration = tags.seconds
        tracks[i].hasArtwork = saveArt(tags.art, for: id)
        tracks[i].needsTags = nil
        byID[id] = tracks[i]
        if saveNow { save() }
    }

    /// Length from the opened audio file, so seeking works before tags are read.
    func setDuration(_ id: UUID, _ seconds: Double) {
        guard seconds > 0, let i = tracks.firstIndex(where: { $0.id == id }), tracks[i].duration <= 0 else { return }
        tracks[i].duration = seconds
        byID[id] = tracks[i]
    }

    /// True when the file is in iCloud and not on the phone yet.
    nonisolated static func isCloudOnly(_ url: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: url.path) { return true }
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        return status == .notDownloaded
    }

    private static func thumbnail(_ image: UIImage) -> UIImage {
        let side: CGFloat = 600
        let scale = min(1, side / max(image.size.width, image.size.height))
        if scale >= 1 { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: editing

    /// Removes songs from Soranix. Copies inside Soranix are deleted; linked files are
    /// never touched (they're remembered so a rescan doesn't bring them back).
    func remove(_ ids: Set<UUID>, deleteFiles: Bool = true, rememberHidden: Bool = true) {
        for id in ids {
            guard let t = byID[id] else { continue }
            if let link = t.link {
                if rememberHidden, let i = links.firstIndex(where: { $0.id == link }) {
                    if links[i].isFolder {
                        links[i].hidden.append(t.path)
                    } else {
                        dropLink(link)
                    }
                }
            } else if deleteFiles {
                try? FileManager.default.removeItem(at: url(for: t))
            }
            try? FileManager.default.removeItem(at: artworkFolder.appendingPathComponent(id.uuidString + ".jpg"))
            artCache.removeObject(forKey: id as NSUUID)
        }
        tracks.removeAll { ids.contains($0.id) }
        for i in playlists.indices { playlists[i].trackIDs.removeAll { ids.contains($0) } }
        reindex()
        save()
    }

    @discardableResult
    func createPlaylist(_ name: String, tracks ids: [UUID] = []) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let p = Playlist(id: UUID(), name: trimmed.isEmpty ? "New Playlist" : trimmed, trackIDs: ids)
        playlists.append(p)
        save()
        return p
    }

    func add(_ ids: [UUID], to playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.append(contentsOf: ids)
        save()
        message = "Added to \(playlists[i].name)"
    }

    func tracks(in playlist: Playlist) -> [Track] { playlist.trackIDs.compactMap { byID[$0] } }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
