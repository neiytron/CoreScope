import AppKit

/// The menu bar train: its own status item, apart from the metric items. Each sample sets the target speed from the
/// rules; a frame timer eases the speed towards it and moves the scenery (or the train).
///
/// Every new image makes AppKit redraw the item and copy it to each menu bar (about 10 ms of main-thread time per frame
/// here), so the frame rate is what costs: like RunCat, the train runs at a few frames a second when slow and up to 15
/// when fast, moving further per frame as it speeds up, but never more than the scenery's half period (beyond that the
/// sleepers would seem to run backwards). Each frame is drawn once into a bitmap, so the copies only blit it. Nothing
/// is redrawn while the train stands still or while the displays sleep.
/// How the train moves from frame to frame, shared by the menu bar item and the settings preview so both run alike.
struct TrainMotion {
    /// Points travelled; the scenery or the passing train is placed by it. A Double keeps half-point precision for
    /// far longer than any uptime, so it is never wrapped (a wrap would make the scenery jump).
    var distance: CGFloat = 0
    /// km/h now.
    var speed: Double = 0

    /// km/h gained per second when speeding up; braking is half as fast again.
    static let acceleration: Double = 160
    /// Frames per second just above a standstill and at the rules' top speed.
    static let fpsRange: ClosedRange<Double> = 2...12

    static func framesPerSecond(speed: Double, topSpeed: Double) -> Double {
        let share = min(1, speed / max(1, topSpeed))
        return fpsRange.lowerBound + (fpsRange.upperBound - fpsRange.lowerBound) * share
    }

    /// One frame: eases towards `target` (or jumps to it), then moves by the distance covered. In "scenery" motion a
    /// frame may move the ground less than half the sleepers' period, or they would seem to run backwards.
    mutating func advance(by dt: Double, target: Double, settings: TrainSettings) {
        if settings.smooth {
            let change = target - speed
            let limit = (change >= 0 ? Self.acceleration : Self.acceleration * 1.5) * dt
            speed += max(-limit, min(limit, change))
        } else {
            speed = target
        }
        if speed <= 0.5 && target <= 0.5 { speed = 0 }
        let step = CGFloat(speed) * TrainSettings.pointsPerKmh * CGFloat(dt)
        distance += settings.motion == .scenery ? min(step, TrainRenderer.maxSceneryStep) : step
    }

    /// The longest time one frame may cover: above the slowest frame interval (with its timer tolerance), short enough
    /// that a stall (sleep, a busy main thread) does not jump the scene.
    static let maxFrameTime: Double = 1.5 / fpsRange.lowerBound
}

/// The car's length follows its value: it eases to a new length instead of jumping to it.
struct TrainFit {
    /// Width the car is sized to now; nil while no value rides in it.
    private(set) var width: CGFloat?
    private(set) var target: CGFloat?

    var isSettled: Bool { width == target }

    /// Frames per second while the length changes; short bursts, as a frame is costly.
    static let fps: Double = 30
    /// About half a second from one length to the next.
    private static let timeConstant: Double = 0.13

    mutating func aim(at new: CGFloat?) {
        target = new
        // Nothing to ease from or to.
        if width == nil || new == nil { width = new }
    }

    mutating func advance(by dt: Double) {
        guard let from = width, let target, from != target else { return }
        // A slow train's last frame may be half a second old; the change still starts from its beginning.
        let step = min(dt, 1 / Self.fps)
        let next = from + (target - from) * CGFloat(1 - exp(-step / Self.timeConstant))
        width = abs(target - next) < 0.25 ? target : next
    }
}

@MainActor
final class TrainItem {
    let statusItem: NSStatusItem
    private let settings: AppSettings
    private let store: MonitorStore
    private let renderer = TrainRenderer()
    private var timer: Timer?
    private var motion = TrainMotion()
    private var fit = TrainFit()
    private var target: Double = 0
    private var value: Double?
    private var lastTick: CFTimeInterval = 0
    private var displaysAsleep = false
    private var observers: [NSObjectProtocol] = []
    private var visibility: NSKeyValueObservation?
    /// What the current image shows; a frame that would look the same is not set again.
    private var drawnKey: DrawKey?

    private struct DrawKey: Equatable {
        var distance: CGFloat
        var speed: Double
        var text: String?
        var valueWidth: CGFloat?
        var dark: Bool
        var scale: CGFloat
        var fontSize: CGFloat
        var settings: TrainSettings
    }

    init(settings: AppSettings, store: MonitorStore, target: AnyObject, action: Selector) {
        self.settings = settings
        self.store = store
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "CoreScopeTrain"
        statusItem.behavior = .removalAllowed
        statusItem.isVisible = true
        if let button = statusItem.button {
            button.target = target
            button.action = action
            button.sendAction(on: [.leftMouseUp, .rightMouseDown])
            button.imagePosition = .imageOnly
            button.toolTip = "CoreScope"
        }
        // ⌘-dragged out of the menu bar: the train is switched off, like the other items.
        let switchOff = MainThreadSettings(settings: settings)
        visibility = statusItem.observe(\.isVisible, options: [.new]) { _, change in
            guard change.newValue == false else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { switchOff.settings?.train.isEnabled = false } }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysAsleep = true; self?.stopTimer() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displaysAsleep = false
                self?.updateTimer()
                self?.draw()
            }
        })
    }

    func remove() {
        stopTimer()
        visibility = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    /// New measurements (every sampling tick) or changed settings.
    func sample() {
        let train = settings.train
        value = train.metric.value(in: store.snapshot)
        target = train.currentRules.speed(for: value)
        if !train.smooth { motion.speed = target }
        let wasSettled = fit.isSettled
        aimFit()
        // The pending frame may be half a second away; a new length should start at once.
        if wasSettled, !fit.isSettled, timer != nil {
            stopTimer()
            scheduleFrame()
        }
        updateTimer()
        draw()
        statusItem.button?.setAccessibilityLabel("\(train.metric.title) \(train.metric.text(value)), \(Int(motion.speed.rounded())) km/h")
    }

    /// The length the car should have for the value it shows now.
    private func aimFit() {
        let train = settings.train
        renderer.fontSize = settings.menuBarFontSize.valuePoints
        let text = train.valuePlacement == .inside ? TrainItem.valueText(train, value: value, speed: motion.speed) : nil
        fit.aim(at: text.map(renderer.insideWidth(of:)))
    }

    private func updateTimer() {
        let moving = motion.speed > 0.5 || target > 0.5
        guard moving || !fit.isSettled, !displaysAsleep else {
            stopTimer()
            return
        }
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        scheduleFrame()
    }

    /// The next frame, sooner the faster the train runs (and while its length changes).
    private func scheduleFrame() {
        let running = TrainMotion.framesPerSecond(speed: motion.speed, topSpeed: settings.train.currentRules.topSpeed)
        let fps = fit.isSettled ? running : max(running, TrainFit.fps)
        let timer = Timer(timeInterval: 1 / fps, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.timer != nil else { return }
                self.tick()
                if self.timer != nil { self.scheduleFrame() }
            }
        }
        timer.tolerance = 0.25 / fps
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(TrainMotion.maxFrameTime, max(0, now - lastTick))
        lastTick = now
        motion.advance(by: dt, target: target, settings: settings.train)
        fit.advance(by: dt)
        // A speed shown in the car changes from frame to frame.
        if settings.train.valueContent == .speed { aimFit() }
        if motion.speed == 0 && target <= 0.5 && fit.isSettled { stopTimer() }
        draw()
    }

    private func draw() {
        guard !displaysAsleep, let button = statusItem.button else { return }
        // Rendered at the sharpest display's scale: AppKit copies this one image to every menu bar.
        let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let train = settings.train
        renderer.fontSize = settings.menuBarFontSize.valuePoints
        let text = TrainItem.valueText(train, value: value, speed: motion.speed)
        let appearance = button.effectiveAppearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
        let dark = appearance == .darkAqua || appearance == .vibrantDark
        // Device-pixel steps: a smaller move would only change the anti-aliasing.
        let quantized = (motion.distance * scale).rounded() / scale
        let valueWidth = fit.width.map { ($0 * scale).rounded() / scale }
        let key = DrawKey(distance: quantized, speed: motion.speed, text: text, valueWidth: valueWidth, dark: dark,
                          scale: scale, fontSize: renderer.fontSize, settings: train)
        guard key != drawnKey else { return }
        drawnKey = key
        let frame = TrainRenderer.Frame(distance: quantized, speed: motion.speed, topSpeed: train.currentRules.topSpeed,
                                        text: text, widestText: TrainItem.widestText(train), valueWidth: valueWidth,
                                        accent: train.metric.accent)
        button.image = renderer.image(train, frame: frame, dark: dark).bitmap(scale: scale)
    }

    /// The value shown in or beside the train: the reading, or the speed (with its unit when beside it).
    static func valueText(_ train: TrainSettings, value: Double?, speed: Double) -> String? {
        switch train.valuePlacement {
        case .none: return nil
        case .inside, .beside:
            guard train.valueContent == .speed else { return train.metric.text(value) }
            return "\(Int(speed.rounded()))" + (train.valuePlacement == .beside ? " km/h" : "")
        }
    }

    /// The widest value to expect in the same format (digits are all one width), which the item keeps room for.
    static func widestText(_ train: TrainSettings) -> String? {
        switch train.valuePlacement {
        case .none: return nil
        case .inside, .beside:
            guard train.valueContent == .metric else { return "000" + (train.valuePlacement == .beside ? " km/h" : "") }
            switch train.metric {
            // A CPU or GPU at rest draws milliwatts; the whole system and the package never do.
            case .cpuPower, .gpuPower: return "000mW"
            case .systemPower, .packagePower: return "000W"
            default: break
            }
            switch train.metric.unit {
            case .percent: return "000%"
            case .temperature: return "000°"
            case .watts: return "000W"
            case .rpm: return "0000"
            }
        }
    }
}

/// Hands the settings to the visibility observer, whose closure only ever touches them on the main queue.
private struct MainThreadSettings: @unchecked Sendable {
    weak var settings: AppSettings?
}

extension NSImage {
    /// The image drawn once into a bitmap at `scale`, keeping its template flag, so drawing it again only blits.
    func bitmap(scale: CGFloat) -> NSImage {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
                                         pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return self }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        image.isTemplate = isTemplate
        return image
    }
}
