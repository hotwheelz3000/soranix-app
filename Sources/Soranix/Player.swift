import Accelerate
import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

struct FileInfo: Equatable {
    var kbps: Int
    var kHz: Int
    var channels: Int
    var kind: String
}

enum RepeatMode: Int, Codable {
    case off, all, one
}

/// Plays local files through AVAudioEngine: player node -> 10-band EQ -> mixer.
/// The EQ is part of the engine, so it keeps working in the background.
@MainActor
final class Player: ObservableObject {
    static let eqFrequencies: [Float] = [60, 170, 310, 600, 1000, 3000, 6000, 12000, 14000, 16000]
    static let eqLabels = ["60", "170", "310", "600", "1K", "3K", "6K", "12K", "14K", "16K"]

    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var fileInfo: FileInfo?
    @Published private(set) var position: Double = 0
    @Published private(set) var queue: [UUID] = []
    @Published private(set) var index: Int = -1
    @Published private(set) var shuffle = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published var volume: Float = 0.9 { didSet { engine.mainMixerNode.outputVolume = volume; saveState() } }
    @Published var eqOn = true { didSet { applyEQ(); saveState() } }
    @Published var eqGains: [Float] = Array(repeating: 0, count: 10) { didSet { applyEQ(); saveState() } }
    @Published var preamp: Float = 0 { didSet { applyEQ(); saveState() } }

    let visuals = Visuals()
    /// Lyrics, Sleep Timer, ReplayGain and Last.fm (see Plugins.swift).
    weak var plugins: Plugins?
    private let library: Library
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 10)
    /// Per-track level (ReplayGain); never bypassed, unlike the EQ.
    private let gainUnit = AVAudioUnitEQ(numberOfBands: 0)
    private var fadeTimer: Timer?
    private var fadeStep = 0
    private var file: AVAudioFile?
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var unshuffled: [UUID] = []
    private var ticker: Timer?
    private var restoring = true

    init(library: Library) {
        self.library = library
        engine.attach(node)
        engine.attach(eq)
        engine.attach(gainUnit)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.eqFrequencies[i]
            band.bandwidth = 1.0
            band.bypass = false
        }
        engine.connect(node, to: gainUnit, format: nil)
        engine.connect(gainUnit, to: eq, format: nil)
        engine.connect(eq, to: engine.mainMixerNode, format: nil)
        installTap()
        configureSession()
        configureRemote()
        observeNotifications()
        loadState()
        restoring = false
        engine.mainMixerNode.outputVolume = volume
        applyEQ()
    }

    // MARK: queue control

    /// Plays `tracks` as the new queue, starting at `start`.
    func play(_ tracks: [Track], startAt start: Int = 0) {
        guard tracks.indices.contains(start) else { return }
        unshuffled = tracks.map(\.id)
        queue = unshuffled
        index = start
        if shuffle { shuffleRemainder() }
        load(queue[index], autoplay: true)
    }

    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        load(queue[i], autoplay: true)
    }

    func playNext(_ ids: [UUID]) {
        if queue.isEmpty { insertAndStart(ids); return }
        queue.insert(contentsOf: ids, at: index + 1)
        unshuffled.append(contentsOf: ids)
        saveState()
    }

    func enqueue(_ ids: [UUID]) {
        if queue.isEmpty { insertAndStart(ids); return }
        queue.append(contentsOf: ids)
        unshuffled.append(contentsOf: ids)
        saveState()
    }

    private func insertAndStart(_ ids: [UUID]) {
        play(ids.compactMap { library.track($0) })
    }

    func removeFromQueue(at offsets: IndexSet) {
        let removingCurrent = offsets.contains(index)
        let removedIDs = offsets.map { queue[$0] }
        let before = offsets.filter { $0 < index }.count
        queue.remove(atOffsets: offsets)
        for id in removedIDs {
            if let u = unshuffled.firstIndex(of: id) { unshuffled.remove(at: u) }
        }
        index -= before
        if queue.isEmpty {
            stop()
            current = nil
            file = nil
            fileInfo = nil
            index = -1
        } else if removingCurrent {
            index = min(index, queue.count - 1)
            load(queue[index], autoplay: isPlaying)
        }
        saveState()
    }

    func moveInQueue(from source: IndexSet, to destination: Int) {
        let currentID = queue.indices.contains(index) ? queue[index] : nil
        queue.move(fromOffsets: source, toOffset: destination)
        if let currentID, let i = queue.firstIndex(of: currentID) { index = i }
        if !shuffle { unshuffled = queue }
        saveState()
    }

    func clearQueue() {
        stop()
        queue = []
        unshuffled = []
        index = -1
        current = nil
        fileInfo = nil
        file = nil
        updateNowPlaying()
        saveState()
    }

    /// Call after songs are deleted from the library.
    func forget(_ ids: Set<UUID>) {
        let offsets = IndexSet(queue.indices.filter { ids.contains(queue[$0]) })
        if !offsets.isEmpty { removeFromQueue(at: offsets) }
    }

    func toggleShuffle() {
        shuffle.toggle()
        if shuffle {
            unshuffled = queue
            shuffleRemainder()
        } else {
            let currentID = queue.indices.contains(index) ? queue[index] : nil
            queue = unshuffled
            if let currentID, let i = queue.firstIndex(of: currentID) { index = i }
        }
        saveState()
    }

    private func shuffleRemainder() {
        guard queue.indices.contains(index) else { queue.shuffle(); return }
        let currentID = queue[index]
        var rest = queue
        rest.remove(at: index)
        rest.shuffle()
        queue = [currentID] + rest
        index = 0
    }

    func cycleRepeat() {
        repeatMode = RepeatMode(rawValue: (repeatMode.rawValue + 1) % 3) ?? .off
        saveState()
    }

    // MARK: transport

    func togglePlay() { isPlaying ? pause() : resume() }

    func resume() {
        if file == nil {
            if queue.indices.contains(index) { load(queue[index], autoplay: true) }
            return
        }
        startEngine()
        node.play()
        isPlaying = true
        startTicker()
        updateNowPlaying()
    }

    func pause() {
        position = currentTime()
        node.pause()
        isPlaying = false
        updateNowPlaying()
        saveState()
    }

    func stop() {
        generation += 1
        node.stop()
        startFrame = 0
        position = 0
        isPlaying = false
        visuals.clear()
        updateNowPlaying()
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1
        } else if repeatMode != .off {
            index = 0
        } else {
            return
        }
        load(queue[index], autoplay: true)
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime() > 3 || index == 0 {
            seek(to: 0)
            return
        }
        index -= 1
        load(queue[index], autoplay: true)
    }

    func seek(to seconds: Double) {
        guard let file else { return }
        let rate = file.processingFormat.sampleRate
        let frame = AVAudioFramePosition(max(0, seconds) * rate)
        let wasPlaying = isPlaying
        schedule(from: min(frame, max(0, file.length - 1)))
        position = Double(startFrame) / rate
        if wasPlaying { node.play() }
        updateNowPlaying()
    }

    var duration: Double { current?.duration ?? 0 }

    // MARK: loading

    private func load(_ id: UUID, autoplay: Bool, at seconds: Double = 0, fetched: Bool = false) {
        guard let track = library.track(id) else {
            // Song is gone; skip it.
            if let i = queue.firstIndex(of: id) { removeFromQueue(at: IndexSet(integer: i)) }
            return
        }
        let fileURL = library.url(for: track)
        if !fetched, Library.isCloudOnly(fileURL) {
            // Linked iCloud song that isn't on the phone: download it, then play.
            library.message = "Downloading \(track.title)…"
            Task { @MainActor in
                await self.library.ensureLocal(fileURL)
                self.load(id, autoplay: autoplay, at: seconds, fetched: true)
            }
            return
        }
        do {
            let f = try AVAudioFile(forReading: fileURL)
            file = f
            if track.duration <= 0 {
                library.setDuration(id, Double(f.length) / f.fileFormat.sampleRate)
            }
            current = library.track(id) ?? track
            if track.needsTags == true {
                // First play of a song added by file name: read its real tags now.
                Task { @MainActor in
                    await self.library.fillTags(id)
                    if self.current?.id == id {
                        self.current = self.library.track(id)
                        self.updateNowPlaying()
                        self.plugins?.tagsUpdated(id)
                    }
                }
            }
            let url = library.url(for: track)
            let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            fileInfo = FileInfo(
                kbps: (current?.duration ?? 0) > 0 ? Int(Double(bytes) * 8 / (current?.duration ?? 1) / 1000) : 0,
                kHz: Int((f.fileFormat.sampleRate / 1000).rounded()),
                channels: Int(f.fileFormat.channelCount),
                kind: url.pathExtension.uppercased())
            generation += 1
            node.stop()
            engine.disconnectNodeOutput(node)
            engine.disconnectNodeOutput(gainUnit)
            engine.connect(node, to: gainUnit, format: f.processingFormat)
            engine.connect(gainUnit, to: eq, format: f.processingFormat)
            // Don't take over the audio session on launch; only when playing.
            if autoplay { startEngine() }
            schedule(from: AVAudioFramePosition(seconds * f.processingFormat.sampleRate))
            position = seconds
            if autoplay {
                node.play()
                isPlaying = true
                startTicker()
            } else {
                isPlaying = false
            }
            updateNowPlaying()
            saveState()
            if let t = current { plugins?.trackLoaded(t, url: url, autoplay: autoplay) }
        } catch {
            library.message = "Can't play \(track.title)"
            isPlaying = false
        }
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        generation += 1
        let gen = generation
        node.stop()
        startFrame = max(0, min(frame, file.length))
        let count = AVAudioFrameCount(max(0, file.length - startFrame))
        guard count > 0 else { return }
        node.scheduleSegment(file, startingFrame: startFrame, frameCount: count, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.trackFinished()
            }
        }
    }

    private func trackFinished() {
        if plugins?.takeStopAfterTrack() == true {
            stop()
            return
        }
        if repeatMode == .one, queue.indices.contains(index) {
            load(queue[index], autoplay: true)
        } else if index + 1 < queue.count || repeatMode == .all {
            next()
        } else {
            stop()
        }
    }

    private func currentTime() -> Double {
        guard let file else { return 0 }
        let rate = file.processingFormat.sampleRate
        if let last = node.lastRenderTime, let t = node.playerTime(forNodeTime: last) {
            return min(Double(startFrame + t.sampleTime) / rate, duration)
        }
        return Double(startFrame) / rate
    }

    private func startEngine() {
        guard !engine.isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        engine.prepare()
        try? engine.start()
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying {
                    self.position = self.currentTime()
                    self.plugins?.tick(0.25)
                }
            }
        }
    }

    // MARK: plug-in controls

    func setTrackGain(_ db: Float) { gainUnit.globalGain = db }

    /// Sleep Timer: stop with a 6-second fadeout, stop, or pause.
    func sleep(_ action: Plugins.SleepAction) {
        guard isPlaying, fadeTimer == nil else { return }
        switch action {
        case .stop: stop()
        case .pause: pause()
        case .fade:
            fadeStep = 0
            fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.fadeTick() }
            }
        }
    }

    private func fadeTick() {
        fadeStep += 1
        let steps = 30
        engine.mainMixerNode.outputVolume = volume * Float(max(0, steps - fadeStep)) / Float(steps)
        guard fadeStep >= steps || !isPlaying else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        if isPlaying { stop() }
        engine.mainMixerNode.outputVolume = volume
    }

    // MARK: EQ

    private func applyEQ() {
        eq.bypass = !eqOn
        eq.globalGain = eqOn ? preamp : 0
        for (i, band) in eq.bands.enumerated() where i < eqGains.count {
            band.gain = eqGains[i]
        }
    }

    // MARK: visualizer tap

    private func installTap() {
        let vis = visuals
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            vis.process(buffer)
        }
    }

    // MARK: system integration

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
    }

    private func configureRemote() {
        let center = MPRemoteCommandCenter.shared()
        // The system calls these on the main thread.
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlay() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let time = e.positionTime
            MainActor.assumeIsolated { self?.seek(to: time) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: isPlaying ? currentTime() : position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let art = library.artwork(for: track) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: art.size) { _ in art }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func observeNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self, let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    if self.isPlaying { self.pause(); self.resumeAfterInterruption = true }
                } else if AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume),
                          self.resumeAfterInterruption {
                    self.resumeAfterInterruption = false
                    self.resume()
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                // Headphones unplugged: pause like every other player.
                if let raw, AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable {
                    self?.pause()
                }
            }
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.recoverEngine() }
        }
    }

    private var resumeAfterInterruption = false

    /// The engine stops itself when the audio route changes; pick up where we were.
    private func recoverEngine() {
        let at = position
        let wasPlaying = isPlaying
        startEngine()
        if file != nil {
            seek(to: at)
            if wasPlaying {
                node.play()
            } else {
                isPlaying = false
            }
        }
    }

    // MARK: saved state

    private struct SavedState: Codable {
        var queue: [UUID]
        var unshuffled: [UUID]
        var index: Int
        var position: Double
        var shuffle: Bool
        var repeatMode: RepeatMode
        var volume: Float
        var eqOn: Bool
        var eqGains: [Float]
        var preamp: Float
    }

    private func saveState() {
        guard !restoring else { return }
        let s = SavedState(queue: queue, unshuffled: unshuffled, index: index, position: position,
                           shuffle: shuffle, repeatMode: repeatMode, volume: volume, eqOn: eqOn,
                           eqGains: eqGains, preamp: preamp)
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: "player") }
    }

    func savePosition() {
        if isPlaying { position = currentTime() }
        saveState()
    }

    private func loadState() {
        guard let data = UserDefaults.standard.data(forKey: "player"),
              let s = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        queue = s.queue.filter { library.track($0) != nil }
        unshuffled = s.unshuffled.filter { library.track($0) != nil }
        shuffle = s.shuffle
        repeatMode = s.repeatMode
        volume = s.volume
        eqOn = s.eqOn
        eqGains = s.eqGains.count == 10 ? s.eqGains : Array(repeating: 0, count: 10)
        preamp = s.preamp
        if queue.indices.contains(s.index) {
            index = s.index
            load(queue[index], autoplay: false, at: s.position)
        }
    }
}

/// Spectrum bars and waveform for the visualizer, filled from the mixer tap.
final class Visuals: ObservableObject, @unchecked Sendable {
    static let barCount = 20
    @Published var bars: [Float] = Array(repeating: 0, count: barCount)
    @Published var peaks: [Float] = Array(repeating: 0, count: barCount)
    @Published var wave: [Float] = Array(repeating: 0, count: 64)
    /// Off while the app is in the background, to save battery.
    var active = true

    private let n = 1024
    private let log2n = vDSP_Length(10)
    private let setup: FFTSetup?
    private var window: [Float]
    private var lastSend = Date.distantPast

    init() {
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        window = [Float](repeating: 0, count: n)
        vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_NORM))
    }

    func clear() {
        DispatchQueue.main.async {
            self.bars = Array(repeating: 0, count: Self.barCount)
            self.wave = Array(repeating: 0, count: 64)
        }
    }

    /// Runs on the audio thread.
    func process(_ buffer: AVAudioPCMBuffer) {
        guard active, let setup, let channel = buffer.floatChannelData?[0] else { return }
        let now = Date()
        guard now.timeIntervalSince(lastSend) > 1.0 / 30 else { return }
        lastSend = now
        let count = min(Int(buffer.frameLength), n)
        guard count > 0 else { return }
        var samples = [Float](repeating: 0, count: n)
        for i in 0..<count { samples[i] = channel[i] }

        // Waveform: 64 points.
        var wave = [Float](repeating: 0, count: 64)
        let step = max(1, count / 64)
        for i in 0..<64 where i * step < count { wave[i] = samples[i * step] }

        // Spectrum.
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(n))
        let half = n / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                guard let rb = rp.baseAddress, let ib = ip.baseAddress else { return }
                var split = DSPSplitComplex(realp: rb, imagp: ib)
                windowed.withUnsafeBufferPointer { sp in
                    guard let sb = sp.baseAddress else { return }
                    sb.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }
        // Group into log-spaced bars, 40 Hz .. 16 kHz.
        let rate = Float(buffer.format.sampleRate)
        let binHz = rate / Float(n)
        var newBars = [Float](repeating: 0, count: Self.barCount)
        for b in 0..<Self.barCount {
            let lo = 40 * pow(400, Float(b) / Float(Self.barCount))
            let hi = 40 * pow(400, Float(b + 1) / Float(Self.barCount))
            let i0 = max(1, Int(lo / binHz))
            let i1 = min(half - 1, max(i0 + 1, Int(hi / binHz)))
            var peak: Float = 0
            for i in i0..<i1 { peak = max(peak, mags[i]) }
            let db = 10 * log10(peak + 1e-9)
            newBars[b] = max(0, min(1, (db + 10) / 60))
        }
        DispatchQueue.main.async {
            for i in 0..<Self.barCount {
                let v = max(newBars[i], self.bars[i] * 0.8)
                self.bars[i] = v
                self.peaks[i] = max(v, self.peaks[i] - 0.02)
            }
            self.wave = wave
        }
    }

    deinit {
        if let setup { vDSP_destroy_fftsetup(setup) }
    }
}
