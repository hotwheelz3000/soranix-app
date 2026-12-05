import AVFoundation
import CryptoKit
import Foundation
import SwiftUI

/// Soranix's General Purpose plug-ins, modeled on MacAmp's (github.com/alexrel/macamp, guide/plugins):
/// Lyrics, Sleep Timer, ReplayGain and Last.fm Scrobbler. iOS can't run add-in code, so they're
/// built in and each one is off until switched on in Plug-ins.
@MainActor
final class Plugins: ObservableObject {
    private let player: Player
    private let library: Library
    private let defaults = UserDefaults.standard

    init(player: Player, library: Library) {
        self.player = player
        self.library = library
        lyricsOn = defaults.bool(forKey: "pl.lyrics")
        lyricsOnline = defaults.object(forKey: "pl.lyricsOnline") as? Bool ?? true
        replayGainOn = defaults.bool(forKey: "pl.rg")
        sleepAction = SleepAction(rawValue: defaults.integer(forKey: "pl.sleepAction")) ?? .fade
        scrobbleOn = defaults.bool(forKey: "pl.lfm")
        lfmKey = defaults.string(forKey: "pl.lfmKey") ?? ""
        lfmSecret = defaults.string(forKey: "pl.lfmSecret") ?? ""
        lfmUser = defaults.string(forKey: "pl.lfmUser") ?? ""
        lfmSession = defaults.string(forKey: "pl.lfmSession") ?? ""
        if let data = defaults.data(forKey: "pl.lfmQueue"),
           let q = try? JSONDecoder().decode([Scrobble].self, from: data) {
            lfmQueue = q
        }
        if let g = defaults.dictionary(forKey: "pl.rgCache") as? [String: [Double]] { gainCache = g }
        try? FileManager.default.createDirectory(at: lyricsFolder, withIntermediateDirectories: true)
        player.plugins = self
        // The track restored at launch was loaded before the plug-ins existed.
        if let t = player.current { trackLoaded(t, url: library.url(for: t), autoplay: false) }
    }

    // MARK: events from the player

    private var currentID: UUID?
    private var played: Double = 0
    private var scrobbled = false
    private var startedAt = Date()

    func trackLoaded(_ track: Track, url: URL, autoplay: Bool) {
        currentID = track.id
        played = 0
        scrobbled = false
        startedAt = Date()
        applyGain(track, url: url)
        if lyricsOn { loadLyrics(track, url: url) } else { lyrics = [] }
        if autoplay { sendNowPlaying(track) }
        prefetchGain()
    }

    /// Real tags were read for a song added by file name.
    func tagsUpdated(_ id: UUID) {
        guard id == currentID, let t = library.track(id) else { return }
        if lyricsOn, lyrics.isEmpty { loadLyrics(t, url: library.url(for: t)) }
        if player.isPlaying { sendNowPlaying(t) }
    }

    /// Called about four times a second while music plays.
    func tick(_ seconds: Double) {
        played += seconds
        guard scrobbleOn, !scrobbled, let id = currentID, let t = library.track(id) else { return }
        // Last.fm's rule: half the song or 4 minutes, songs over 30 seconds only.
        guard t.duration > 30, played >= min(t.duration / 2, 240) else { return }
        scrobbled = true
        lfmQueue.append(Scrobble(artist: t.artist, track: t.title, album: t.album == "Unknown Album" ? "" : t.album,
                                 timestamp: Int(startedAt.timeIntervalSince1970), duration: Int(t.duration)))
        saveQueue()
        Task { await flushScrobbles() }
    }

    // MARK: Sleep Timer

    enum SleepChoice: Int, CaseIterable, Identifiable {
        case off = 0, m15 = 15, m30 = 30, m45 = 45, m60 = 60, m90 = 90, m120 = 120, endOfTrack = -1
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .off: return "Off"
            case .endOfTrack: return "End of track"
            default: return "\(rawValue) min"
            }
        }
    }

    enum SleepAction: Int, CaseIterable, Identifiable {
        case fade, stop, pause
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .fade: return "Stop with fadeout"
            case .stop: return "Stop"
            case .pause: return "Pause"
            }
        }
    }

    /// Not saved: after a restart the timer is always off, so it never stops music unexpectedly.
    @Published var sleepChoice: SleepChoice = .off { didSet { armSleep() } }
    @Published var sleepAction: SleepAction { didSet { defaults.set(sleepAction.rawValue, forKey: "pl.sleepAction") } }
    @Published private(set) var sleepDeadline: Date?
    private var sleepTimer: Timer?

    private func armSleep() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepDeadline = nil
        guard sleepChoice.rawValue > 0 else { return }
        let deadline = Date().addingTimeInterval(Double(sleepChoice.rawValue) * 60)
        sleepDeadline = deadline
        sleepTimer = Timer.scheduledTimer(withTimeInterval: deadline.timeIntervalSinceNow, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.sleepFired() }
        }
    }

    private func sleepFired() {
        player.sleep(sleepAction)
        sleepChoice = .off
    }

    /// "End of track": playback stops when the current song ends, then the timer turns off.
    func takeStopAfterTrack() -> Bool {
        guard sleepChoice == .endOfTrack else { return false }
        sleepChoice = .off
        return true
    }

    // MARK: ReplayGain

    @Published var replayGainOn: Bool {
        didSet {
            defaults.set(replayGainOn, forKey: "pl.rg")
            if let t = player.current { applyGain(t, url: library.url(for: t)) }
        }
    }

    /// Track id -> [gain dB, peak], so each song is read or measured once.
    private var gainCache: [String: [Double]] = [:]
    private var measuring: Set<UUID> = []

    private func applyGain(_ track: Track, url: URL) {
        guard replayGainOn else { player.setTrackGain(0); return }
        if let g = gainCache[track.id.uuidString], g.count == 2 {
            player.setTrackGain(Self.safeGain(g[0], peak: g[1]))
            return
        }
        player.setTrackGain(0)
        measure(track.id, url: url)
    }

    private func measure(_ id: UUID, url: URL) {
        guard !measuring.contains(id), !Library.isCloudOnly(url) else { return }
        measuring.insert(id)
        Task { @MainActor in
            let result = await Task.detached(priority: .utility) { Loudness.gain(of: url) }.value
            measuring.remove(id)
            guard let result else { return }
            gainCache[id.uuidString] = [result.gain, result.peak]
            defaults.set(gainCache, forKey: "pl.rgCache")
            if replayGainOn, currentID == id { player.setTrackGain(Self.safeGain(result.gain, peak: result.peak)) }
        }
    }

    /// Measures the next song in the queue ahead of time.
    private func prefetchGain() {
        guard replayGainOn, player.queue.indices.contains(player.index + 1),
              let next = library.track(player.queue[player.index + 1]),
              gainCache[next.id.uuidString] == nil else { return }
        measure(next.id, url: library.url(for: next))
    }

    /// Raises quiet songs only as far as their peak allows (no clipping).
    private static func safeGain(_ gain: Double, peak: Double) -> Float {
        var g = gain
        if peak > 0 { g = min(g, -20 * log10(peak)) }
        return Float(max(-24, min(g, 15)))
    }

    // MARK: Lyrics

    struct LyricLine: Identifiable, Hashable {
        let id: Int
        let time: Double?
        let text: String
    }

    @Published var lyricsOn: Bool {
        didSet {
            defaults.set(lyricsOn, forKey: "pl.lyrics")
            if lyricsOn, let t = player.current { loadLyrics(t, url: library.url(for: t)) }
        }
    }

    @Published var lyricsOnline: Bool { didSet { defaults.set(lyricsOnline, forKey: "pl.lyricsOnline") } }
    @Published private(set) var lyrics: [LyricLine] = []
    @Published private(set) var lyricsStatus = ""
    private var lyricsTask: Task<Void, Never>?

    private var lyricsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Soranix/Lyrics", isDirectory: true)
    }

    var lyricsSynced: Bool { lyrics.first?.time != nil }

    /// Index of the line being sung at `position`.
    func lyricIndex(at position: Double) -> Int? {
        guard lyricsSynced else { return nil }
        return lyrics.lastIndex { ($0.time ?? 0) <= position + 0.15 }
    }

    private func loadLyrics(_ track: Track, url: URL) {
        lyricsTask?.cancel()
        lyrics = []
        lyricsStatus = "Looking for lyrics…"
        let cache = lyricsFolder.appendingPathComponent(track.id.uuidString + ".lrc")
        let online = lyricsOnline && track.needsTags != true
        lyricsTask = Task { @MainActor in
            var text: String?
            var source = ""
            if let cached = try? String(contentsOf: cache, encoding: .utf8) {
                text = cached
                source = "cache"
            }
            if text == nil, let tag = await Self.tagLyrics(url) {
                text = tag
                source = "tags"
            }
            if text == nil {
                let lrc = url.deletingPathExtension().appendingPathExtension("lrc")
                if let side = (try? String(contentsOf: lrc, encoding: .utf8)) ?? (try? String(contentsOf: lrc, encoding: .isoLatin1)) {
                    text = side
                    source = ".lrc file"
                }
            }
            if text == nil, online {
                lyricsStatus = "Searching LRCLIB…"
                text = await Self.lrclib(track)
                source = "LRCLIB"
                if let text { try? text.write(to: cache, atomically: true, encoding: .utf8) }
            }
            guard !Task.isCancelled, currentID == track.id else { return }
            if let text, !text.isEmpty {
                lyrics = Self.parseLRC(text)
                lyricsStatus = source
            } else {
                lyricsStatus = online || !lyricsOnline ? "No lyrics found" : "Play the song to read its tags first"
            }
        }
    }

    /// Unsynced lyrics stored in the file (ID3 USLT or iTunes ©lyr).
    private static func tagLyrics(_ url: URL) async -> String? {
        guard !Library.isCloudOnly(url) else { return nil }
        let items = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
        for item in items {
            let id = item.identifier?.rawValue.lowercased() ?? ""
            guard id.contains("uslt") || id.contains("lyr") || item.identifier == .iTunesMetadataLyrics else { continue }
            if let s = try? await item.load(.stringValue), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
        }
        return nil
    }

    private struct LRCLibAnswer: Decodable {
        var syncedLyrics: String?
        var plainLyrics: String?
    }

    /// lrclib.net: exact match by artist, title and length, then a search.
    private static func lrclib(_ track: Track) async -> String? {
        func get(_ path: String, _ query: [URLQueryItem]) async -> Data? {
            var c = URLComponents(string: "https://lrclib.net/api/" + path)
            c?.queryItems = query
            guard let url = c?.url else { return nil }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue("Soranix iOS (github.com/hotwheelz3000/soranix-app)", forHTTPHeaderField: "User-Agent")
            guard let answer = try? await URLSession.shared.data(for: req),
                  (answer.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return answer.0
        }
        var q = [URLQueryItem(name: "artist_name", value: track.artist), URLQueryItem(name: "track_name", value: track.title)]
        if track.album != "Unknown Album" { q.append(URLQueryItem(name: "album_name", value: track.album)) }
        if track.duration > 0 { q.append(URLQueryItem(name: "duration", value: String(Int(track.duration.rounded())))) }
        if let data = await get("get", q), let a = try? JSONDecoder().decode(LRCLibAnswer.self, from: data),
           let text = a.syncedLyrics?.nilIfEmpty ?? a.plainLyrics?.nilIfEmpty {
            return text
        }
        let s = [URLQueryItem(name: "artist_name", value: track.artist), URLQueryItem(name: "track_name", value: track.title)]
        if let data = await get("search", s), let list = try? JSONDecoder().decode([LRCLibAnswer].self, from: data) {
            let synced = list.first { $0.syncedLyrics?.isEmpty == false }
            return synced?.syncedLyrics ?? list.first?.plainLyrics?.nilIfEmpty
        }
        return nil
    }

    /// "[01:23.45]line" (several stamps per line allowed); text without stamps stays plain.
    nonisolated static func parseLRC(_ text: String) -> [LyricLine] {
        let stamp = #/\[(\d+):(\d+(?:[.:]\d+)?)\]/#
        var timed: [(Double, String)] = []
        var plain: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let matches = line.matches(of: stamp)
            if matches.isEmpty {
                // Skip tags like [ar:Artist]; keep everything else.
                if line.hasPrefix("["), line.hasSuffix("]"), line.contains(":") { continue }
                plain.append(line)
                continue
            }
            var rest = line
            for m in matches { rest = rest.replacingOccurrences(of: String(m.0), with: "") }
            rest = rest.trimmingCharacters(in: .whitespaces)
            for m in matches {
                let min = Double(m.1) ?? 0
                let sec = Double(m.2.replacingOccurrences(of: ":", with: ".")) ?? 0
                timed.append((min * 60 + sec, rest))
            }
        }
        if !timed.isEmpty {
            return timed.sorted { $0.0 < $1.0 }.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
        }
        while plain.first?.isEmpty == true { plain.removeFirst() }
        return plain.enumerated().map { LyricLine(id: $0.offset, time: nil, text: $0.element) }
    }

    // MARK: Last.fm Scrobbler

    struct Scrobble: Codable {
        var artist: String
        var track: String
        var album: String
        var timestamp: Int
        var duration: Int
    }

    @Published var scrobbleOn: Bool { didSet { defaults.set(scrobbleOn, forKey: "pl.lfm") } }
    @Published var lfmKey: String { didSet { defaults.set(lfmKey, forKey: "pl.lfmKey") } }
    @Published var lfmSecret: String { didSet { defaults.set(lfmSecret, forKey: "pl.lfmSecret") } }
    @Published private(set) var lfmUser: String
    @Published private(set) var lfmSession: String
    @Published private(set) var lfmQueue: [Scrobble] = []
    @Published private(set) var lfmStatus = ""
    private var flushing = false

    var lfmConnected: Bool { !lfmSession.isEmpty }

    /// Signs in with Last.fm's mobile login; the password is sent once and never stored.
    func connect(username: String, password: String) async {
        lfmStatus = "Connecting…"
        let key = lfmKey.trimmingCharacters(in: .whitespaces)
        let secret = lfmSecret.trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, !secret.isEmpty else { lfmStatus = "Enter your API key and shared secret"; return }
        let json = await call(["method": "auth.getMobileSession", "username": username, "password": password],
                              key: key, secret: secret)
        if let session = json?["session"] as? [String: Any], let sk = session["key"] as? String {
            lfmSession = sk
            lfmUser = session["name"] as? String ?? username
            defaults.set(lfmSession, forKey: "pl.lfmSession")
            defaults.set(lfmUser, forKey: "pl.lfmUser")
            lfmStatus = ""
            await flushScrobbles()
        } else {
            lfmStatus = (json?["message"] as? String) ?? "Couldn't reach Last.fm"
        }
    }

    func disconnect() {
        lfmSession = ""
        lfmUser = ""
        defaults.removeObject(forKey: "pl.lfmSession")
        defaults.removeObject(forKey: "pl.lfmUser")
    }

    private func sendNowPlaying(_ t: Track) {
        guard scrobbleOn, lfmConnected, t.duration > 30 || t.duration == 0 else { return }
        var p = ["method": "track.updateNowPlaying", "artist": t.artist, "track": t.title, "sk": lfmSession]
        if t.album != "Unknown Album" { p["album"] = t.album }
        if t.duration > 0 { p["duration"] = String(Int(t.duration)) }
        Task { _ = await call(p, key: lfmKey, secret: lfmSecret) }
    }

    /// Sends waiting scrobbles, 50 at a time; without network they stay queued for later.
    func flushScrobbles() async {
        guard scrobbleOn, lfmConnected, !flushing, !lfmQueue.isEmpty else { return }
        flushing = true
        defer { flushing = false }
        while !lfmQueue.isEmpty {
            let batch = Array(lfmQueue.prefix(50))
            var p = ["method": "track.scrobble", "sk": lfmSession]
            for (i, s) in batch.enumerated() {
                p["artist[\(i)]"] = s.artist
                p["track[\(i)]"] = s.track
                p["timestamp[\(i)]"] = String(s.timestamp)
                if s.duration > 0 { p["duration[\(i)]"] = String(s.duration) }
                if !s.album.isEmpty { p["album[\(i)]"] = s.album }
            }
            guard let json = await call(p, key: lfmKey, secret: lfmSecret) else { return }
            if let code = json["error"] as? Int {
                // 9: session expired or revoked.
                if code == 9 { disconnect() }
                lfmStatus = json["message"] as? String ?? "Last.fm error \(code)"
                return
            }
            lfmQueue.removeFirst(batch.count)
            saveQueue()
            lfmStatus = ""
        }
    }

    private func saveQueue() {
        if let data = try? JSONEncoder().encode(lfmQueue) { defaults.set(data, forKey: "pl.lfmQueue") }
    }

    /// A signed POST to the Last.fm API; nil when the network is down.
    private func call(_ params: [String: String], key: String, secret: String) async -> [String: Any]? {
        guard let url = URL(string: "https://ws.audioscrobbler.com/2.0/") else { return nil }
        var p = params
        p["api_key"] = key
        p["api_sig"] = Self.signature(p, secret: secret)
        p["format"] = "json"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = p.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&")
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(body.utf8)
        guard let answer = try? await URLSession.shared.data(for: req) else { return nil }
        return (try? JSONSerialization.jsonObject(with: answer.0)) as? [String: Any]
    }

    /// md5 of every "keyvalue" sorted by key, then the secret (Last.fm's api_sig).
    nonisolated static func signature(_ params: [String: String], secret: String) -> String {
        let s = params.keys.sorted().map { $0 + (params[$0] ?? "") }.joined() + secret
        return Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// ReplayGain level of a file: from its tags, or measured by EBU R128 / ITU-R BS.1770
/// against -18 LUFS (the ReplayGain 2.0 reference). Runs off the main thread.
enum Loudness {
    struct Result {
        var gain: Double
        var peak: Double
    }

    static func gain(of url: URL) -> Result? {
        tagGain(url) ?? measure(url)
    }

    /// REPLAYGAIN_TRACK_GAIN / _PEAK in ID3 TXXX, Vorbis comments (FLAC) or iTunes freeform atoms.
    static func tagGain(_ url: URL) -> Result? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let chunk = 512 * 1024
        var blobs: [Data] = []
        if let head = try? h.read(upToCount: chunk) { blobs.append(head) }
        // MP4 files often keep their tags at the end.
        if let size = try? h.seekToEnd(), size > UInt64(chunk) {
            try? h.seek(toOffset: size - UInt64(chunk))
            if let tail = try? h.read(upToCount: chunk) { blobs.append(tail) }
        }
        for blob in blobs {
            let text = String(decoding: blob.map { $0 < 128 ? $0 : 32 }, as: UTF8.self)
            if let g = number(after: "replaygain_track_gain", in: text) {
                return Result(gain: g, peak: number(after: "replaygain_track_peak", in: text) ?? 1)
            }
        }
        return nil
    }

    static func number(after key: String, in text: String) -> Double? {
        guard let r = text.range(of: key, options: .caseInsensitive) else { return nil }
        let window = text[r.upperBound...].prefix(64)
        guard let m = window.firstMatch(of: #/[-+]?\d+(?:\.\d+)?/#) else { return nil }
        return Double(m.0)
    }

    /// Integrated loudness with K-weighting and the two gates (-70 LUFS absolute, -10 LU relative).
    static func measure(_ url: URL) -> Result? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate > 0, channels > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else { return nil }
        var filters = (0..<channels).map { _ in KWeighting(rate: rate) }
        let weights = (0..<channels).map { c -> Double in
            if channels == 6 { return c == 3 ? 0 : (c >= 4 ? 1.41 : 1) }
            return 1
        }
        let segment = max(1, Int(rate / 10))  // 100 ms
        var segEnergy: [Double] = []
        var acc = 0.0
        var filled = 0
        var peak: Float = 0
        while file.framePosition < file.length {
            do { try file.read(into: buffer) } catch { break }
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            var i = 0
            while i < n {
                let take = min(segment - filled, n - i)
                for c in 0..<channels where weights[c] > 0 {
                    let p = data[c]
                    var sum = 0.0
                    var f = filters[c]
                    for k in i..<(i + take) {
                        let x = p[k]
                        if abs(x) > peak { peak = abs(x) }
                        let y = f.process(Double(x))
                        sum += y * y
                    }
                    filters[c] = f
                    acc += sum * weights[c]
                }
                filled += take
                i += take
                if filled == segment {
                    segEnergy.append(acc / Double(segment))
                    acc = 0
                    filled = 0
                }
            }
        }
        // 400 ms blocks with 75% overlap = 4 consecutive 100 ms segments.
        guard segEnergy.count >= 4 else { return nil }
        var blocks: [Double] = []
        for s in 0...(segEnergy.count - 4) {
            blocks.append((segEnergy[s] + segEnergy[s + 1] + segEnergy[s + 2] + segEnergy[s + 3]) / 4)
        }
        func lufs(_ z: Double) -> Double { -0.691 + 10 * log10(max(z, 1e-12)) }
        let absGated = blocks.filter { lufs($0) > -70 }
        guard !absGated.isEmpty else { return Result(gain: 0, peak: Double(peak)) }
        let relative = lufs(absGated.reduce(0, +) / Double(absGated.count)) - 10
        let gated = absGated.filter { lufs($0) > relative }
        guard !gated.isEmpty else { return Result(gain: 0, peak: Double(peak)) }
        let loudness = lufs(gated.reduce(0, +) / Double(gated.count))
        return Result(gain: -18 - loudness, peak: Double(peak))
    }

    /// BS.1770 pre-filter (high shelf) and RLB high-pass, for any sample rate.
    struct KWeighting {
        private var b1: [Double], a1: [Double], b2: [Double], a2: [Double]
        private var x1 = (0.0, 0.0), y1 = (0.0, 0.0), x2 = (0.0, 0.0), y2 = (0.0, 0.0)

        init(rate: Double) {
            var f0 = 1681.974450955533
            let g = 3.999843853973347
            var q = 0.7071752369554196
            var k = tan(Double.pi * f0 / rate)
            let vh = pow(10, g / 20)
            let vb = pow(vh, 0.4996667741545416)
            var a0 = 1 + k / q + k * k
            b1 = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0]
            a1 = [2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
            f0 = 38.13547087602444
            q = 0.5003270373238773
            k = tan(Double.pi * f0 / rate)
            a0 = 1 + k / q + k * k
            b2 = [1, -2, 1]
            a2 = [2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
        }

        mutating func process(_ x: Double) -> Double {
            let s = b1[0] * x + b1[1] * x1.0 + b1[2] * x1.1 - a1[0] * y1.0 - a1[1] * y1.1
            x1 = (x, x1.0)
            y1 = (s, y1.0)
            let y = b2[0] * s + b2[1] * x2.0 + b2[2] * x2.1 - a2[0] * y2.0 - a2[1] * y2.1
            x2 = (s, x2.0)
            y2 = (y, y2.0)
            return y
        }
    }
}
