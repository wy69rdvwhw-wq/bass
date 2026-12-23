import AVFoundation
import MediaPlayer
import SwiftUI

// MARK: - Sound settings

let eqFrequencies: [Float] = [20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630,
                              800, 1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000,
                              12500, 16000, 20000]

struct SoundSettings: Codable, Equatable {
    var bands = [Float](repeating: 0, count: 31)
    var preamp: Float = 0
    var sub: Float = 0
    var subFreq: Float = 45
    var boom: Float = 0          // the "808" band
    var boomFreq: Float = 55
    var boomWidth: Float = 1.0
    var punch: Float = 0
    var mud: Float = 0
    var treble: Float = 0
    var speed: Float = 1
    var reverb: Float = 0
    var room: Int = 2
    var echo: Float = 0
    var echoTime: Float = 0.3
    var dryBassBelow: Float = 250
    var balance: Float = 0
    var autoHeadroom = true
    var limiter = true
}

struct SoundPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    var settings: SoundSettings

    static func make(_ name: String, _ edit: (inout SoundSettings) -> Void) -> SoundPreset {
        var s = SoundSettings()
        edit(&s)
        return SoundPreset(name: name, settings: s)
    }

    static let builtIn: [SoundPreset] = [
        make("Flat") { _ in },
        make("808 Heavy") { s in
            s.sub = 6; s.boom = 7; s.boomFreq = 52; s.punch = 2; s.mud = -3
        },
        make("Rage") { s in
            s.sub = 8; s.boom = 6; s.boomFreq = 60; s.punch = 4; s.mud = -4; s.treble = 2
        },
        make("Sub Rumble") { s in
            s.sub = 11; s.subFreq = 40; s.boom = 4; s.boomFreq = 40; s.mud = -3
        },
        make("Slowed + Reverb") { s in
            s.speed = 0.85; s.reverb = 0.35; s.room = 2; s.sub = 4; s.boom = 3; s.mud = -2
        }
    ]
}

struct FilterSpec {
    var type: AVAudioUnitEQFilterType
    var freq: Float
    var gain: Float
    var width: Float   // octaves

    static func list(for s: SoundSettings) -> [FilterSpec] {
        var out = eqFrequencies.enumerated().map {
            FilterSpec(type: .parametric, freq: $0.element, gain: s.bands[$0.offset], width: 0.33)
        }
        out.append(FilterSpec(type: .lowShelf, freq: s.subFreq, gain: s.sub, width: 1))
        out.append(FilterSpec(type: .parametric, freq: s.boomFreq, gain: s.boom, width: s.boomWidth))
        out.append(FilterSpec(type: .parametric, freq: 100, gain: s.punch, width: 0.8))
        out.append(FilterSpec(type: .parametric, freq: 300, gain: s.mud, width: 1.2))
        out.append(FilterSpec(type: .highShelf, freq: 8000, gain: s.treble, width: 1))
        return out
    }

    /// Approximate gain of this filter at a frequency (standard biquad formulas).
    func response(at f: Double, sampleRate: Double = 44100) -> Double {
        if gain == 0 { return 0 }
        let a = pow(10, Double(gain) / 40)
        let w0 = 2 * Double.pi * Double(freq) / sampleRate
        let c = cos(w0), sn = sin(w0)
        var b0 = 0.0, b1 = 0.0, b2 = 0.0, a0 = 0.0, a1 = 0.0, a2 = 0.0
        switch type {
        case .lowShelf, .highShelf:
            let k = 2 * sqrt(a) * (sn / 2 * sqrt(2.0))
            let d: Double = type == .lowShelf ? 1 : -1
            b0 = a * ((a + 1) - d * (a - 1) * c + k)
            b1 = d * 2 * a * ((a - 1) - d * (a + 1) * c)
            b2 = a * ((a + 1) - d * (a - 1) * c - k)
            a0 = (a + 1) + d * (a - 1) * c + k
            a1 = d * -2 * ((a - 1) + d * (a + 1) * c)
            a2 = (a + 1) + d * (a - 1) * c - k
        default:
            let alpha = sn * sinh(log(2.0) / 2 * Double(width) * w0 / sn)
            b0 = 1 + alpha * a; b1 = -2 * c; b2 = 1 - alpha * a
            a0 = 1 + alpha / a; a1 = -2 * c; a2 = 1 - alpha / a
        }
        let w = 2 * Double.pi * f / sampleRate
        func power(_ x0: Double, _ x1: Double, _ x2: Double) -> Double {
            let re = x0 + x1 * cos(w) + x2 * cos(2 * w)
            let im = x1 * sin(w) + x2 * sin(2 * w)
            return re * re + im * im
        }
        return 10 * log10(power(b0, b1, b2) / power(a0, a1, a2))
    }

    /// How far the whole EQ curve goes above 0 dB.
    static func peakBoost(_ filters: [FilterSpec]) -> Float {
        var peak = 0.0
        for i in 0...200 {
            let f = 20 * pow(1000, Double(i) / 200)
            peak = max(peak, filters.reduce(0) { $0 + $1.response(at: f) })
        }
        return Float(peak)
    }
}

// MARK: - Player

enum RepeatMode: Int { case off, all, one }

final class PlaybackProgress: ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0
}

final class Player: ObservableObject {
    @Published var settings = SoundSettings() {
        didSet { if settings != oldValue { apply(); saveSettings() } }
    }
    @Published var userPresets: [SoundPreset] = []
    @Published var current: Track?
    @Published var isPlaying = false
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var headroom: Float = 0
    @Published var errorText: String?
    let progress = PlaybackProgress()

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let preMix = AVAudioMixerNode()
    private let varispeed = AVAudioUnitVarispeed()
    private let eqLow = AVAudioUnitEQ(numberOfBands: 16)
    private let eqHigh = AVAudioUnitEQ(numberOfBands: 15)
    private let tone = AVAudioUnitEQ(numberOfBands: 5)
    private let reverbCut = AVAudioUnitEQ(numberOfBands: 1)
    private let reverb = AVAudioUnitReverb()
    private let reverbMix = AVAudioMixerNode()
    private let echoCut = AVAudioUnitEQ(numberOfBands: 1)
    private let echo = AVAudioUnitDelay()
    private let echoMix = AVAudioMixerNode()
    private let sum = AVAudioMixerNode()
    private let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_PeakLimiter,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0, componentFlagsMask: 0))

    private var file: AVAudioFile?
    private var startFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var queue: [Track] = []
    private var index = 0
    private var timer: Timer?
    private var loadedRoom = -1
    private var artwork: MPMediaItemArtwork?

    init() {
        loadSettings()
        buildGraph()
        apply()
        setupRemoteControls()
        observeAudioSession()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func buildGraph() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let nodes: [AVAudioNode] = [node, preMix, varispeed, eqLow, eqHigh, tone, reverbCut, reverb,
                                    reverbMix, echoCut, echo, echoMix, sum, limiter]
        nodes.forEach { engine.attach($0) }
        engine.connect(node, to: preMix, format: format)
        engine.connect(preMix, to: varispeed, format: format)
        engine.connect(varispeed, to: eqLow, format: format)
        engine.connect(eqLow, to: eqHigh, format: format)
        engine.connect(eqHigh, to: tone, format: format)
        // Split: clean signal, plus reverb and echo that never get the low end.
        engine.connect(tone, to: [AVAudioConnectionPoint(node: sum, bus: 0),
                                  AVAudioConnectionPoint(node: reverbCut, bus: 0),
                                  AVAudioConnectionPoint(node: echoCut, bus: 0)],
                       fromBus: 0, format: format)
        engine.connect(reverbCut, to: reverb, format: format)
        engine.connect(reverb, to: reverbMix, format: format)
        engine.connect(reverbMix, to: sum, fromBus: 0, toBus: 1, format: format)
        engine.connect(echoCut, to: echo, format: format)
        engine.connect(echo, to: echoMix, format: format)
        engine.connect(echoMix, to: sum, fromBus: 0, toBus: 2, format: format)
        engine.connect(sum, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        reverb.wetDryMix = 100
        echo.wetDryMix = 100
        echo.feedback = 35
    }

    // MARK: Apply settings

    private func apply() {
        let s = settings
        let filters = FilterSpec.list(for: s)
        for (i, spec) in filters.enumerated() {
            let band: AVAudioUnitEQFilterParameters
            if i < 16 { band = eqLow.bands[i] }
            else if i < 31 { band = eqHigh.bands[i - 16] }
            else { band = tone.bands[i - 31] }
            band.filterType = spec.type
            band.frequency = spec.freq
            band.gain = spec.gain
            band.bandwidth = spec.width
            band.bypass = false
        }
        headroom = s.autoHeadroom ? FilterSpec.peakBoost(filters) : 0
        eqLow.globalGain = max(-96, min(24, s.preamp - headroom))

        varispeed.rate = s.speed
        for cut in [reverbCut, echoCut] {
            cut.bands[0].filterType = .highPass
            cut.bands[0].frequency = s.dryBassBelow
            cut.bands[0].bypass = false
        }
        if loadedRoom != s.room {
            let rooms: [AVAudioUnitReverbPreset] = [.smallRoom, .mediumHall, .largeHall2, .plate, .cathedral]
            reverb.loadFactoryPreset(rooms[min(max(s.room, 0), rooms.count - 1)])
            reverb.wetDryMix = 100
            loadedRoom = s.room
        }
        reverbMix.outputVolume = s.reverb
        echoMix.outputVolume = s.echo
        echo.delayTime = TimeInterval(s.echoTime)
        node.pan = s.balance
        limiter.bypass = !s.limiter
        updateNowPlaying()
    }

    // MARK: Presets and saving

    func savePreset(named name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        userPresets.removeAll { $0.name == clean }
        userPresets.append(SoundPreset(name: clean, settings: settings))
        savePresets()
    }

    func deletePreset(_ preset: SoundPreset) {
        userPresets.removeAll { $0.id == preset.id }
        savePresets()
    }

    private func savePresets() {
        UserDefaults.standard.set(try? JSONEncoder().encode(userPresets), forKey: "presets")
    }

    private func saveSettings() {
        UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: "settings")
    }

    private func loadSettings() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "settings"),
           let s = try? JSONDecoder().decode(SoundSettings.self, from: data), s.bands.count == 31 {
            settings = s
        }
        if let data = d.data(forKey: "presets"),
           let p = try? JSONDecoder().decode([SoundPreset].self, from: data) {
            userPresets = p
        }
    }

    // MARK: Playback

    func play(_ track: Track, in list: [Track]) {
        queue = list
        index = list.firstIndex(of: track) ?? 0
        load(autoplay: true)
    }

    func playNext(_ track: Track) {
        if current == nil { play(track, in: [track]); return }
        queue.insert(track, at: min(index + 1, queue.count))
    }

    private func load(autoplay: Bool) {
        guard queue.indices.contains(index) else { return }
        let track = queue[index]
        do {
            let newFile = try AVAudioFile(forReading: track.url)
            generation += 1
            node.stop()
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: preMix, format: newFile.processingFormat)
            node.pan = settings.balance
            file = newFile
            current = track
            errorText = nil
            progress.duration = Double(newFile.length) / newFile.processingFormat.sampleRate
            progress.position = 0
            artwork = track.image.map { img in
                MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            }
            schedule(from: 0)
            isPlaying = false
            updateNowPlaying()
            if autoplay { resume() }
        } catch {
            errorText = "Couldn't play \(track.title): \(error.localizedDescription)"
        }
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        generation += 1
        let mine = generation
        node.stop()
        startFrame = max(0, min(frame, file.length - 1))
        let count = AVAudioFrameCount(max(1, file.length - startFrame))
        node.scheduleSegment(file, startingFrame: startFrame, frameCount: count, at: nil,
                             completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, mine == self.generation, self.isPlaying else { return }
                self.trackEnded()
            }
        }
    }

    func resume() {
        guard file != nil else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
                seek(to: progress.position)
            }
            node.play()
            isPlaying = true
            updateNowPlaying()
        } catch {
            errorText = error.localizedDescription
        }
    }

    func pause() {
        tick()
        node.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func toggle() { isPlaying ? pause() : resume() }

    func seek(to seconds: Double) {
        guard let file else { return }
        let rate = file.processingFormat.sampleRate
        let wasPlaying = isPlaying
        schedule(from: AVAudioFramePosition(seconds * rate))
        progress.position = Double(startFrame) / rate
        if wasPlaying && engine.isRunning { node.play() }
        updateNowPlaying()
    }

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        if shuffle && queue.count > 1 {
            var i = index
            while i == index { i = Int.random(in: 0..<queue.count) }
            index = i
        } else if index + 1 < queue.count {
            index += 1
        } else {
            index = 0
            if auto && repeatMode == .off { load(autoplay: false); return }
        }
        load(autoplay: true)
    }

    func previous() {
        if progress.position > 3 || index == 0 { seek(to: 0); return }
        index -= 1
        load(autoplay: true)
    }

    func remove(_ track: Track) {
        let wasCurrent = current == track
        queue.removeAll { $0 == track }
        if wasCurrent {
            generation += 1
            node.stop()
            file = nil
            current = nil
            isPlaying = false
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        } else if let current {
            index = queue.firstIndex(of: current) ?? 0
        }
    }

    private func trackEnded() {
        if repeatMode == .one {
            seek(to: 0)
            node.play()
        } else {
            next(auto: true)
        }
    }

    private func tick() {
        guard isPlaying, let file,
              let render = node.lastRenderTime,
              let time = node.playerTime(forNodeTime: render) else { return }
        let seconds = Double(startFrame + time.sampleTime) / file.processingFormat.sampleRate
        progress.position = max(0, min(seconds, progress.duration))
    }

    // MARK: Lock screen, headphones, interruptions

    private func updateNowPlaying() {
        guard let track = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPlaybackDuration: progress.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: progress.position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(settings.speed) : 0
        ]
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func setupRemoteControls() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.resume(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.seek(to: e.positionTime)
            return .success
        }
    }

    private func observeAudioSession() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                self?.pause()
            } else {
                let opts = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) {
                    self?.resume()
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            guard let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            self?.pause()
        }
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.isPlaying else { return }
            self.isPlaying = false
            self.resume()
            self.seek(to: self.progress.position)
            self.node.play()
        }
    }
}
