import AVFoundation
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct Track: Codable, Identifiable, Hashable {
    var id: UUID
    /// Path relative to the app's Documents folder.
    var path: String
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var hasArtwork: Bool
    var added: Date
}

struct Playlist: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var trackIDs: [UUID]
}

private struct LibraryFile: Codable {
    var tracks: [Track]
    var playlists: [Playlist]
}

/// Songs live in Documents/Music (visible in the Files app under "On My iPhone >
/// Soranix"). Tags, playlists and cover art live in Application Support.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var tracks: [Track] = []
    @Published var playlists: [Playlist] = []
    @Published private(set) var importing = false
    @Published var message: String?

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aif", "aiff", "caf", "alac", "mp4"]

    let documents: URL
    let musicFolder: URL
    private let supportFolder: URL
    private let artworkFolder: URL
    private let dbURL: URL
    private var byID: [UUID: Track] = [:]
    private var scanning = false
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

    func url(for track: Track) -> URL { documents.appendingPathComponent(track.path) }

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
        reindex()
    }

    func save() {
        let file = LibraryFile(tracks: tracks, playlists: playlists)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: dbURL, options: .atomic)
        }
    }

    private func reindex() {
        byID = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
    }

    // MARK: importing

    /// Brings picked songs (or every audio file inside picked folders) into Documents/Music.
    /// `move` is for files the picker already copied into the app's temp folder.
    /// Everything else is read through NSFileCoordinator, which downloads iCloud
    /// files that aren't on the phone yet.
    func importItems(_ urls: [URL], move: Bool = false) async {
        guard !urls.isEmpty else { return }
        importing = true
        defer { importing = false }
        var files: [URL] = []
        var lists: [URL] = []
        var scoped: [URL] = []
        for url in urls {
            if url.startAccessingSecurityScopedResource() { scoped.append(url) }
            files.append(contentsOf: Self.audioFiles(in: url))
            lists.append(contentsOf: Self.files(in: url, matching: Self.playlistExtensions))
        }
        if files.isEmpty, !lists.isEmpty {
            // Just playlists: match them to songs already in Soranix.
            var notes: [String] = []
            for list in lists { notes.append(await importPlaylist(list, local: move)) }
            if move { lists.forEach { try? FileManager.default.removeItem(at: $0) } }
            scoped.forEach { $0.stopAccessingSecurityScopedResource() }
            message = notes.joined(separator: "\n")
            return
        }
        if !files.isEmpty {
            message = files.count == 1 ? "Importing 1 song…" : "Importing \(files.count) songs…"
        }
        var added = 0
        var reused = 0
        var failed: [String] = []
        // Songs by the folder they came from, for folder playlists.
        var folderSongs: [URL: [UUID]] = [:]
        let pickedFolders = urls.filter { $0.hasDirectoryPath }
        for src in files {
            // Already imported (same file name and size): reuse it instead of copying again.
            if let existing = existingTrack(matching: src) {
                reused += 1
                folderSongs[src.deletingLastPathComponent().standardizedFileURL, default: []].append(existing)
                continue
            }
            let dest = uniqueDestination(for: src.lastPathComponent)
            do {
                if move {
                    try FileManager.default.moveItem(at: src, to: dest)
                } else {
                    try await Task.detached { try Self.coordinatedCopy(from: src, to: dest) }.value
                }
            } catch {
                failed.append(src.lastPathComponent)
                continue
            }
            if let id = await addTrack(at: dest) {
                added += 1
                folderSongs[src.deletingLastPathComponent().standardizedFileURL, default: []].append(id)
            } else {
                try? FileManager.default.removeItem(at: dest)
                failed.append(src.lastPathComponent)
            }
        }
        // Playlists picked along with songs (or found in a folder) go after the songs,
        // so they can match the songs just added.
        var notes: [String] = []
        for list in lists { notes.append(await importPlaylist(list, local: move)) }
        if move { lists.forEach { try? FileManager.default.removeItem(at: $0) } }
        scoped.forEach { $0.stopAccessingSecurityScopedResource() }
        finishImport(added: added)
        // Each picked folder (and each folder inside it) that holds songs becomes a playlist.
        if !pickedFolders.isEmpty {
            var made: [String] = []
            for (folder, ids) in folderSongs.sorted(by: { $0.key.path < $1.key.path }) where !ids.isEmpty {
                let name = folder.lastPathComponent
                if let i = playlists.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    playlists[i].trackIDs = ids
                } else {
                    playlists.append(Playlist(id: UUID(), name: name, trackIDs: ids))
                }
                made.append(name)
            }
            if !made.isEmpty {
                save()
                let list = made.count == 1 ? "playlist \(made[0])" : "\(made.count) playlists"
                notes.append("Made \(list)" + (reused > 0 ? " (\(reused) songs were already here)" : ""))
            }
        }
        if !notes.isEmpty, failed.isEmpty {
            message = ([added > 0 ? "Added \(added) songs" : nil].compactMap { $0 } + notes).joined(separator: "\n")
            return
        }
        if files.isEmpty {
            message = "No audio files found"
        } else if let first = failed.first {
            let more = failed.count > 1 ? " (+\(failed.count - 1) more)" : ""
            message = (added > 0 ? "Added \(added). " : "") + "Couldn't read \(first)\(more)"
        }
    }

    /// A song already in the library with the same original file name and size.
    private func existingTrack(matching src: URL) -> UUID? {
        let name = src.lastPathComponent.lowercased()
        let srcSize = (try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? nil
        for t in tracks where (t.path as NSString).lastPathComponent.lowercased() == name {
            guard let srcSize else { return t.id }
            let size = try? url(for: t).resourceValues(forKeys: [.fileSizeKey]).fileSize
            if size == srcSize { return t.id }
        }
        return nil
    }

    // MARK: M3U playlists (e.g. exported from Flacbox)

    static let playlistExtensions: Set<String> = ["m3u", "m3u8"]

    private struct M3UEntry {
        var path: String
        var artist: String?
        var title: String?
    }

    /// Makes (or refreshes) a playlist named after the .m3u file, using songs already in
    /// the library. Returns a one-line result for the toast.
    private func importPlaylist(_ url: URL, local: Bool) async -> String {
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
            let file = (t.path as NSString).lastPathComponent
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
    func scanDocuments() async {
        // Closing the Files picker makes the app active again, which starts a scan
        // while the import is still copying; let the import handle those files.
        guard !importing, !scanning else { return }
        scanning = true
        defer { scanning = false }
        let known = Set(tracks.map(\.path))
        var added = 0
        for url in Self.audioFiles(in: documents) {
            let rel = relativePath(url)
            if known.contains(rel) || rel.hasPrefix("Inbox/") { continue }
            if await addTrack(at: url) != nil { added += 1 }
        }
        // Forget songs whose files were removed outside the app.
        let missing = tracks.filter { !FileManager.default.fileExists(atPath: url(for: $0).path) }
        if !missing.isEmpty { remove(Set(missing.map(\.id)), deleteFiles: false) }
        finishImport(added: added)
    }

    private func finishImport(added: Int) {
        if added > 0 {
            reindex()
            save()
            message = added == 1 ? "Added 1 song" : "Added \(added) songs"
        }
    }

    private static func audioFiles(in url: URL) -> [URL] { files(in: url, matching: audioExtensions) }

    private static func files(in url: URL, matching extensions: Set<String>) -> [URL] {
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

    @discardableResult
    private func addTrack(at url: URL) async -> UUID? {
        let rel = relativePath(url)
        if let existing = tracks.first(where: { $0.path == rel }) { return existing.id }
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
        let fileName = url.deletingPathExtension().lastPathComponent
        var title = await text(.commonIdentifierTitle)
        var artist = await text(.commonIdentifierArtist)
        let album = await text(.commonIdentifierAlbumName)
        // "Artist - Title.mp3" when the file has no tags.
        if title == nil {
            let parts = fileName.components(separatedBy: " - ")
            if parts.count >= 2, artist == nil {
                artist = parts[0]
                title = parts.dropFirst().joined(separator: " - ")
            } else {
                title = fileName
            }
        }
        let id = UUID()
        var hasArt = false
        if let artItem = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await artItem.load(.dataValue),
           let image = UIImage(data: data) {
            let jpeg = Self.thumbnail(image).jpegData(compressionQuality: 0.85)
            if let jpeg, (try? jpeg.write(to: artworkFolder.appendingPathComponent(id.uuidString + ".jpg"))) != nil {
                hasArt = true
            }
        }
        let track = Track(id: id, path: rel, title: title ?? fileName,
                          artist: artist ?? "Unknown Artist", album: album ?? "Unknown Album",
                          duration: seconds, hasArtwork: hasArt, added: Date())
        tracks.append(track)
        byID[id] = track
        return id
    }

    private static func thumbnail(_ image: UIImage) -> UIImage {
        let side: CGFloat = 600
        let scale = min(1, side / max(image.size.width, image.size.height))
        if scale >= 1 { return image }
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    // MARK: editing

    func remove(_ ids: Set<UUID>, deleteFiles: Bool = true) {
        for id in ids {
            guard let t = byID[id] else { continue }
            if deleteFiles { try? FileManager.default.removeItem(at: url(for: t)) }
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
