// The C functions video_tvos.m calls, over one AetherEngine kept for the app's life. All of them on the main thread,
// which is the thread the app draws on. What the engine knows is read once a frame (oa_state), nothing calls back.
import AetherEngine
import AVFoundation
import Combine
import Foundation
import UIKit

/// The slots oa_state fills; video_tvos.m has the same list.
private enum Slot: Int, CaseIterable {
    case phase, live, seeking, time, duration, buffered, width, height, fps, format, audio, tracks
}
private enum Phase: Double {
    case idle = 0, loading, playing, paused, buffering, ended, error
}

@MainActor
private final class Player {
    static var shared: Player?

    let engine: AetherEngine
    let container = UIView(frame: .zero)
    private let video = AetherPlayerView(frame: .zero)
    private let subtitles = SubtitleView(frame: .zero)
    private var bag: Set<AnyCancellable> = []

    private var generation = 0
    private var active = false
    private var opening = false
    private var live = false
    private(set) var failure: String?
    private var wantPaused = false
    private var waitingSeek: (Double, Bool)?
    private var seekSerial = 0
    private var seekRunning = false
    private var rate: Float = 1
    private var tick = 0.0
    private var tickAt = 0.0
    private var shown = 0.0
    private var box = CGRect(x: 0, y: 0, width: 1, height: 1)
    private var cues: [SubtitleCue] = []

    init(window: UIWindow) throws {
        EngineLog.handler = { line in fputs("[aether] \(line)\n", stderr) }
        engine = try AetherEngine()
        container.frame = window.bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.backgroundColor = .black
        container.clipsToBounds = true
        container.isUserInteractionEnabled = false
        container.isHidden = true
        container.addSubview(video)
        container.addSubview(subtitles)
        window.insertSubview(container, at: 0)
        engine.bind(view: video)
        engine.clock.$currentTime.sink { [weak self] seconds in
            guard let self, seconds.isFinite else { return }
            tick = seconds
            tickAt = CACurrentMediaTime()
        }.store(in: &bag)
        engine.clock.$sourceTime.sink { [weak self] seconds in self?.drawSubtitles(at: seconds) }.store(in: &bag)
        engine.$subtitleCues.sink { [weak self] cues in
            guard let self else { return }
            self.cues = cues
            drawSubtitles(at: engine.sourceTime)
        }.store(in: &bag)
    }

    func load(_ url: URL, at start: Double, paused: Bool, audioDelay: Double) {
        generation += 1
        let mine = generation
        active = true
        opening = true
        live = false
        failure = nil
        wantPaused = paused
        waitingSeek = nil
        seekSerial += 1
        seekRunning = false
        tick = max(0, start)
        tickAt = CACurrentMediaTime()
        shown = tick
        cues = []
        subtitles.show(images: [], text: nil)
        layout()
        container.isHidden = false
        var options = LoadOptions()
        options.autoplay = !paused
        options.audioDelaySeconds = min(2, max(-2, audioDelay))
        Task { @MainActor [weak self] in
            guard let self, mine == generation else { return }
            do {
                _ = try await engine.load(url: url, startPosition: start > 0 ? start : nil, options: options)
                guard mine == generation else { return }
                opening = false
                if rate != 1 { engine.setRate(rate) }
                if wantPaused { engine.pause() } else { engine.play() }
                if let (to, exact) = waitingSeek {
                    waitingSeek = nil
                    seek(to: to, exact: exact)
                }
            } catch is CancellationError {
                return
            } catch {
                guard mine == generation else { return }
                opening = false
                failure = String(describing: error)
            }
        }
    }

    func stop() {
        generation += 1
        active = false
        opening = false
        live = false
        failure = nil
        waitingSeek = nil
        seekSerial += 1
        seekRunning = false
        cues = []
        subtitles.show(images: [], text: nil)
        engine.stop()
        container.isHidden = true
    }

    func setPaused(_ on: Bool) {
        wantPaused = on
        guard active, !opening else { return } // the load that is running applies it when it is done
        if on { engine.pause() } else { engine.play() }
    }

    func seek(to seconds: Double, exact: Bool) {
        guard active else { return }
        if opening {
            waitingSeek = (seconds, exact)
            return
        }
        seekSerial += 1
        let mine = seekSerial
        seekRunning = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await engine.seek(to: seconds, exact: exact)
            guard mine == seekSerial else { return }
            seekRunning = false
            shown = engine.currentTime
        }
    }

    func setRate(_ r: Float) {
        rate = r
        if active, !opening { engine.setRate(r) }
    }

    func place(_ r: CGRect) {
        guard r != box else { return }
        box = r
        layout()
    }

    private func layout() {
        let b = container.bounds
        let f = CGRect(x: b.width * box.minX, y: b.height * box.minY, width: b.width * box.width,
                       height: b.height * box.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = f
        subtitles.frame = f
        CATransaction.commit()
    }

    /// The engine's clock ticks about ten times a second; between two ticks the time goes on by itself, so that the
    /// app's own subtitles appear when they are due.
    private func now(playing: Bool) -> Double {
        var t = tick
        if playing { t += min(CACurrentMediaTime() - tickAt, 0.25) * Double(rate) }
        if playing, t < shown, shown - t < 0.4 { t = shown }
        shown = t
        return t
    }

    func read(_ out: UnsafeMutablePointer<Double>, _ count: Int) {
        var v = [Double](repeating: 0, count: Slot.allCases.count)
        func put(_ s: Slot, _ x: Double) { v[s.rawValue] = x.isFinite ? x : 0 }
        var phase = Phase.idle
        if active {
            if !opening, !live, engine.hasFirstFrameReadyForDisplay { live = true }
            if failure != nil {
                phase = .error
            } else if opening {
                phase = .loading
            } else {
                switch engine.state {
                case .idle, .loading: phase = live ? .buffering : .loading
                case .playing: phase = engine.isBuffering ? .buffering : .playing
                case .paused: phase = .paused
                case .seeking: phase = wantPaused ? .paused : .buffering
                case .ended: phase = .ended
                case .error(let message):
                    failure = message
                    phase = .error
                @unknown default: phase = .buffering
                }
                if phase == .playing, !live { phase = .loading }
            }
        }
        let seeking = seekRunning || waitingSeek != nil || (active && !opening && engine.isSeeking)
        put(.phase, phase.rawValue)
        put(.live, live ? 1 : 0)
        put(.seeking, seeking ? 1 : 0)
        put(.time, now(playing: phase == .playing && !seeking))
        if active, !opening {
            put(.duration, engine.duration)
            put(.buffered, engine.bufferedPosition)
            put(.width, Double(engine.sourceVideoWidth))
            put(.height, Double(engine.sourceVideoHeight))
            put(.fps, engine.sourceVideoFrameRate ?? 0)
            let format: Double
            switch engine.sourceVideoFormat {
            case .sdr: format = 1
            case .hdr10: format = 2
            case .hdr10Plus: format = 3
            case .hlg: format = 4
            case .dolbyVision: format = 5
            @unknown default: format = 1
            }
            put(.format, format)
            let audio = engine.audioTracks
            put(.audio, Double(audio.firstIndex { $0.id == engine.activeAudioTrackIndex } ?? -1))
            // changes whenever the lists do: the app reads them again then
            var h = 17
            for t in audio { h = (h &* 31 &+ t.id + 1) & 0xffffff }
            h = (h &* 31 &+ 7) & 0xffffff
            for t in engine.subtitleTracks { h = (h &* 31 &+ t.id + 1) & 0xffffff }
            put(.tracks, Double(h))
        } else {
            put(.audio, -1)
        }
        for i in 0..<min(count, v.count) { out[i] = v[i] }
    }

    func list(audio: Bool) -> [TrackInfo] { audio ? engine.audioTracks : engine.subtitleTracks }

    private func drawSubtitles(at seconds: Double) {
        guard !cues.isEmpty, seconds.isFinite else {
            subtitles.show(images: [], text: nil)
            return
        }
        var images: [(Int, SubtitleImage)] = []
        var lines: [String] = []
        for cue in cues where cue.startTime <= seconds && seconds < cue.endTime {
            if case .image(let image) = cue.body { images.append((cue.id, image)) } else if let t = cue.text { lines.append(t) }
        }
        subtitles.videoSize = CGSize(width: Int(engine.sourceVideoWidth), height: Int(engine.sourceVideoHeight))
        subtitles.show(images: images, text: lines.isEmpty ? nil : lines.joined(separator: "\n"))
    }
}

/// The subtitles inside the file, when the app asks the player for them (pictures above all: the app draws text itself).
@MainActor
private final class SubtitleView: UIView {
    var videoSize = CGSize.zero
    private let label = UILabel()
    private var pictures: [(Int, SubtitleImage, CALayer)] = []
    private var text: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.numberOfLines = 0
        label.textAlignment = .center
        addSubview(label)
    }
    required init?(coder: NSCoder) { nil }

    func show(images: [(Int, SubtitleImage)], text: String?) {
        if images.map(\.0) != pictures.map(\.0) {
            pictures.forEach { $0.2.removeFromSuperlayer() }
            pictures = images.map { id, image in
                let l = CALayer()
                l.contents = image.cgImage
                layer.addSublayer(l)
                return (id, image, l)
            }
            setNeedsLayout()
        }
        guard text != self.text else { return }
        self.text = text
        label.attributedText = text.map {
            NSAttributedString(string: $0, attributes: [
                .font: UIFont.systemFont(ofSize: max(20, bounds.height * 0.048), weight: .semibold),
                .foregroundColor: UIColor.white, .strokeColor: UIColor.black, .strokeWidth: -3.0,
            ])
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let size = label.sizeThatFits(CGSize(width: bounds.width * 0.86, height: bounds.height))
        label.frame = CGRect(x: (bounds.width - size.width) / 2, y: bounds.height * 0.94 - size.height,
                             width: size.width, height: size.height)
        // the pictures' canvas lies over the video as wide as it, centred up and down (AetherEngine, SubtitleImage)
        if videoSize.width > 0, videoSize.height > 0, bounds.width > 0 {
            let k = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
            let w = videoSize.width * k
            for (_, image, l) in pictures {
                let c = image.canvasSize.width > 0 && image.canvasSize.height > 0 ? image.canvasSize : videoSize
                let h = w * c.height / c.width
                l.frame = CGRect(x: bounds.midX - w / 2 + image.position.minX * w,
                                 y: bounds.midY - h / 2 + image.position.minY * h,
                                 width: image.position.width * w, height: image.position.height * h)
            }
        }
        CATransaction.commit()
    }
}

private func copy(_ s: String, _ out: UnsafeMutablePointer<CChar>?, _ cap: Int32) {
    guard let out, cap > 0 else { return }
    _ = s.withCString { strlcpy(out, $0, Int(cap)) }
}

@_cdecl("oa_start")
public func oa_start(_ window: UnsafeMutableRawPointer) -> Int32 {
    MainActor.assumeIsolated {
        if Player.shared != nil { return 1 }
        let w = Unmanaged<UIWindow>.fromOpaque(window).takeUnretainedValue()
        do {
            Player.shared = try Player(window: w)
            return 1
        } catch {
            fputs("[aether] could not start: \(error)\n", stderr)
            return 0
        }
    }
}
@_cdecl("oa_load")
public func oa_load(_ url: UnsafePointer<CChar>, _ at: Double, _ paused: Int32, _ audioDelay: Double) -> Int32 {
    MainActor.assumeIsolated {
        guard let p = Player.shared, let u = URL(string: String(cString: url)) else { return 0 }
        p.load(u, at: at, paused: paused != 0, audioDelay: audioDelay)
        return 1
    }
}
@_cdecl("oa_stop")
public func oa_stop() { MainActor.assumeIsolated { Player.shared?.stop() } }
@_cdecl("oa_pause")
public func oa_pause(_ on: Int32) { MainActor.assumeIsolated { Player.shared?.setPaused(on != 0) } }
@_cdecl("oa_seek")
public func oa_seek(_ to: Double, _ exact: Int32) {
    MainActor.assumeIsolated { Player.shared?.seek(to: to, exact: exact != 0) }
}
@_cdecl("oa_rate")
public func oa_rate(_ r: Float) { MainActor.assumeIsolated { Player.shared?.setRate(r) } }
@_cdecl("oa_volume")
public func oa_volume(_ v: Float) { MainActor.assumeIsolated { Player.shared?.engine.volume = v } }
@_cdecl("oa_audio_delay")
public func oa_audio_delay(_ s: Double) { MainActor.assumeIsolated { Player.shared?.engine.setAudioDelay(s) } }
/// Where the whole picture goes, as shares of the window from its top left; it may reach outside (Fill and Zoom).
@_cdecl("oa_place")
public func oa_place(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
    MainActor.assumeIsolated { Player.shared?.place(CGRect(x: x, y: y, width: w, height: h)) }
}
@_cdecl("oa_state")
public func oa_state(_ out: UnsafeMutablePointer<Double>, _ count: Int32) {
    MainActor.assumeIsolated { Player.shared?.read(out, Int(count)) }
}
@_cdecl("oa_error")
public func oa_error(_ out: UnsafeMutablePointer<CChar>, _ cap: Int32) {
    MainActor.assumeIsolated { copy(Player.shared?.failure ?? "", out, cap) }
}
/// One track of the file: 1 when there is one at i.
@_cdecl("oa_track")
public func oa_track(_ audio: Int32, _ i: Int32, _ lang: UnsafeMutablePointer<CChar>, _ langCap: Int32,
                     _ name: UnsafeMutablePointer<CChar>, _ nameCap: Int32, _ codec: UnsafeMutablePointer<CChar>,
                     _ codecCap: Int32, _ channels: UnsafeMutablePointer<Int32>,
                     _ forced: UnsafeMutablePointer<Int32>) -> Int32 {
    MainActor.assumeIsolated {
        guard let l = Player.shared?.list(audio: audio != 0), i >= 0, Int(i) < l.count else { return 0 }
        let t = l[Int(i)]
        copy(t.language ?? "", lang, langCap)
        copy(t.name, name, nameCap)
        copy(t.codec, codec, codecCap)
        channels.pointee = Int32(t.channels)
        forced.pointee = t.isForced ? 1 : 0
        return 1
    }
}
@_cdecl("oa_select")
public func oa_select(_ audio: Int32, _ i: Int32) {
    MainActor.assumeIsolated {
        guard let p = Player.shared else { return }
        let l = p.list(audio: audio != 0)
        if i < 0 || Int(i) >= l.count {
            if audio == 0 { p.engine.clearSubtitle() }
        } else if audio != 0 {
            p.engine.selectAudioTrack(index: l[Int(i)].id)
        } else {
            p.engine.selectSubtitleTrack(index: l[Int(i)].id)
        }
    }
}
