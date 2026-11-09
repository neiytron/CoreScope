import AppKit

/// Draws one frame of the menu bar train: one car seen from the side, either a bullet train (a low sloping nose,
/// windshield, window band, side stripe) or a local diesel railcar (a boxy body with an upright front, a door, a few
/// square windows, bogies and a roof unit), on a rail with sleepers, with optional catenary poles and speed lines, and
/// optionally the value cut out of the car or written beside it. Everything is drawn with paths at menu bar height,
/// facing right; a left-facing train is the mirror image. Monochrome frames are template images (the menu bar tints
/// them; the windows and the value show the bar through them).
final class TrainRenderer {
    struct Frame {
        /// Points travelled so far; the scenery or the train is placed by it.
        var distance: CGFloat
        var speed: Double
        /// The highest speed of the rules (scale of the speed colour and the speed lines).
        var topSpeed: Double
        /// Value text, when it is shown.
        var text: String?
        var accent: NSColor
    }

    /// Font size of the menu bar items (the value text follows it).
    var fontSize: CGFloat = 12 { didSet { if fontSize != oldValue { slot = (0, nil, 0) } } }
    /// Width kept for the value text: grows at once, shrinks only after a minute of narrower values. It starts over
    /// when what is shown changes (placement, content, metric), so one setting's width never carries into another.
    private var slot: (width: CGFloat, narrowSince: Date?, recent: CGFloat) = (0, nil, 0)
    private var slotKey = ""

    private var height: CGFloat { NSStatusBar.system.thickness }
    private let railY: CGFloat = 18
    /// Sleepers repeat every this many points; a frame may move the ground less than half of it (see TrainItem).
    private static let sleeperSpacing: CGFloat = 7
    static let maxSceneryStep: CGFloat = 3
    /// The status item already keeps 8 pt on either side; this is only the gap between the car and the track's end.
    private let margin: CGFloat = 1.5
    /// Room behind the car for the speed lines.
    private let trail: CGFloat = 5

    private var insideFont: NSFont { .monospacedDigitSystemFont(ofSize: min(8.5, max(7.5, fontSize - 3)), weight: .bold) }
    private var besideFont: NSFont { .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium) }

    private func textWidth(_ s: String, _ font: NSFont) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: font]).width)
    }

    private func slotWidth(_ needed: CGFloat) -> CGFloat {
        let now = Date()
        if needed >= slot.width {
            slot = (needed, nil, 0)
        } else if let since = slot.narrowSince {
            slot.recent = max(slot.recent, needed)
            if now.timeIntervalSince(since) >= 60 { slot = (slot.recent, nil, 0) }
        } else {
            slot.narrowSince = now
            slot.recent = needed
        }
        return slot.width
    }

    // MARK: Car shapes

    /// One car, facing right, starting at `x`: what is filled, what is cut out of it, and where a value fits.
    private struct Car {
        var length: CGFloat
        var fills: [NSBezierPath]
        var cutouts: [NSBezierPath]
        /// Horizontal span for the value, and the vertical centre it is written on.
        var textSpan: ClosedRange<CGFloat>
        var textY: CGFloat
    }

    /// `valueWidth`: room the value needs when it rides in the car; the car grows only for that.
    private func car(_ style: TrainSettings.Style, x: CGFloat, valueWidth: CGFloat?) -> Car {
        switch style {
        case .shinkansen: return shinkansen(x: x, valueWidth: valueWidth)
        case .local: return local(x: x, valueWidth: valueWidth)
        }
    }

    /// Bullet train lead car: flat roof, then a long smooth slope down to a low rounded tip.
    private func shinkansen(x: CGFloat, valueWidth: CGFloat?) -> Car {
        let top: CGFloat = 7, bottom: CGFloat = 16.5, nose: CGFloat = 13
        let cabin = max(12, (valueWidth ?? 0) + 5)
        let length = cabin + nose
        let end = x + length, noseStart = x + cabin
        let body = NSBezierPath()
        body.move(to: NSPoint(x: x, y: bottom))
        body.line(to: NSPoint(x: x, y: top + 1))
        body.curve(to: NSPoint(x: x + 1, y: top), controlPoint1: NSPoint(x: x, y: top + 0.4), controlPoint2: NSPoint(x: x + 0.4, y: top))
        body.line(to: NSPoint(x: noseStart, y: top))
        body.curve(to: NSPoint(x: end, y: bottom - 1.4), controlPoint1: NSPoint(x: noseStart + nose * 0.5, y: top),
                   controlPoint2: NSPoint(x: end - nose * 0.1, y: bottom - 4))
        body.curve(to: NSPoint(x: end - 2, y: bottom), controlPoint1: NSPoint(x: end + 0.3, y: bottom - 0.5),
                   controlPoint2: NSPoint(x: end - 0.8, y: bottom))
        body.close()

        // Windshield: the upper part of the slope, inside the outline, ending in a slanted rear edge.
        let shield = NSBezierPath()
        shield.move(to: NSPoint(x: noseStart + 0.5, y: top + 1.5))
        shield.line(to: NSPoint(x: noseStart + 3.5, y: top + 1.5))
        shield.curve(to: NSPoint(x: noseStart + 7, y: top + 3.5), controlPoint1: NSPoint(x: noseStart + 5.2, y: top + 1.6),
                     controlPoint2: NSPoint(x: noseStart + 6.3, y: top + 2.5))
        shield.line(to: NSPoint(x: noseStart - 1, y: top + 3.5))
        shield.close()
        var cutouts = [shield]
        if valueWidth == nil {
            // Window band along the cabin, and the stripe along the whole car.
            cutouts.append(NSBezierPath(rect: NSRect(x: x + 2, y: top + 2, width: cabin - 4.5, height: 1.5)))
            cutouts.append(NSBezierPath(rect: NSRect(x: x + 1.5, y: bottom - 2.5, width: (length - nose * 0.35 - 1.5).rounded(), height: 1)))
        } else {
            // The value takes the cabin; the stripe stays on the nose.
            cutouts.append(NSBezierPath(rect: NSRect(x: noseStart, y: bottom - 2.5, width: (nose * 0.65).rounded(), height: 1)))
        }
        return Car(length: length, fills: [body], cutouts: cutouts, textSpan: (x + 1)...(noseStart - 1.2), textY: (top + bottom) / 2)
    }

    /// Local diesel railcar: a boxy body with an upright front, a door, square windows, bogies and a roof unit.
    private func local(x: CGFloat, valueWidth: CGFloat?) -> Car {
        let top: CGFloat = 5.5, bottom: CGFloat = 16
        let rear = max(12, (valueWidth ?? 0) + 4)
        let length = rear + 9.5
        let end = x + length
        let body = NSBezierPath()
        body.move(to: NSPoint(x: x, y: bottom))
        body.line(to: NSPoint(x: x, y: top + 1.6))
        body.curve(to: NSPoint(x: x + 1.6, y: top), controlPoint1: NSPoint(x: x, y: top + 0.7), controlPoint2: NSPoint(x: x + 0.7, y: top))
        body.line(to: NSPoint(x: end - 1.8, y: top))
        body.curve(to: NSPoint(x: end, y: top + 1.8), controlPoint1: NSPoint(x: end - 0.8, y: top), controlPoint2: NSPoint(x: end, y: top + 0.8))
        body.line(to: NSPoint(x: end, y: bottom))
        body.close()
        let roofUnit = NSBezierPath(roundedRect: NSRect(x: (x + length * 0.42).rounded(), y: top - 1.5, width: 4, height: 1.5),
                                    xRadius: 0.5, yRadius: 0.5)
        let bogies = [x + 1, end - 6.5].map {
            NSBezierPath(roundedRect: NSRect(x: $0, y: bottom + 0.5, width: 5.5, height: 1.5), xRadius: 0.7, yRadius: 0.7)
        }

        let windowTop = top + 2, windowHeight: CGFloat = 3
        // The cab's side window at the front, then the door, then the passenger windows; under a value, the windows and
        // the stripe make way for it.
        var cutouts = [NSBezierPath(rect: NSRect(x: end - 3, y: windowTop, width: 2, height: windowHeight))]
        cutouts.append(NSBezierPath(rect: NSRect(x: end - 7, y: windowTop, width: 2, height: bottom - windowTop - 1.5)))
        if valueWidth == nil {
            var wx = x + 1.5
            while wx + 2.5 <= end - 8.5 {
                cutouts.append(NSBezierPath(rect: NSRect(x: wx, y: windowTop, width: 2.5, height: windowHeight)))
                wx += 3.5
            }
            cutouts.append(NSBezierPath(rect: NSRect(x: x + 1, y: bottom - 2.5, width: (length - 9).rounded(), height: 1)))
        }
        return Car(length: length, fills: [body, roofUnit] + bogies, cutouts: cutouts,
                   textSpan: (x + 1)...(end - 8.5), textY: (top + bottom) / 2)
    }

    // MARK: Frame

    func image(_ settings: TrainSettings, frame: Frame, dark: Bool) -> NSImage {
        let key = "\(settings.valuePlacement.rawValue)|\(settings.valueContent.rawValue)|\(settings.metric.rawValue)"
        if key != slotKey {
            slotKey = key
            slot = (0, nil, 0)
        }
        let template = settings.colorMode == .monochrome
        let primary: NSColor = template ? .black : (dark ? .white : .black)
        let body: NSColor
        switch settings.colorMode {
        case .monochrome: body = .black
        case .speed: body = LevelColor.ns(min(1, frame.speed / max(1, frame.topSpeed)))
        case .metric: body = frame.accent
        }
        let scenery = primary.withAlphaComponent(0.45)

        let inside = settings.valuePlacement == .inside ? frame.text : nil
        let beside = settings.valuePlacement == .beside ? frame.text : nil
        let insideWidth = inside.map { slotWidth(textWidth($0, insideFont)) }
        let besideWidth = beside.map { slotWidth(textWidth($0, besideFont)) }
        let length = car(settings.style, x: 0, valueWidth: insideWidth).length
        let stage: CGFloat = settings.motion == .scenery
            ? margin + length + (settings.showSpeedLines ? trail : margin)
            : max(CGFloat(settings.stageWidth), length + 10)
        let total = stage + (besideWidth.map { $0 + 4 } ?? 0)
        // The train sits still in "scenery" motion (room for the speed lines behind it); otherwise it enters at the
        // near end and leaves at the far one, starting from the middle so a standing train is in view.
        let x0: CGFloat = settings.motion == .scenery
            ? stage - margin - length
            : (frame.distance + length + (stage - length) / 2).truncatingRemainder(dividingBy: stage + length) - length
        let shape = car(settings.style, x: x0, valueWidth: insideWidth)
        let mirror = settings.direction == .left
        let bob: CGFloat = frame.speed > 0.5 && Int(frame.distance / 6) % 2 == 1 ? 0.5 : 0

        let image = NSImage(size: NSSize(width: ceil(total), height: height), flipped: true) { [self] _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: stage, height: height))
            if mirror {
                ctx.translateBy(x: stage, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }

            // Scenery: in "scenery" motion the ground runs backwards under the train.
            let shift = settings.motion == .scenery ? -frame.distance : 0
            scenery.setFill()
            if settings.showPoles {
                let spacing: CGFloat = 38
                var x = shift.truncatingRemainder(dividingBy: spacing) - spacing + 10
                while x < stage + 2 {
                    NSBezierPath(rect: NSRect(x: x, y: 2, width: 1, height: railY - 2)).fill()
                    NSBezierPath(rect: NSRect(x: x - 1.5, y: 2, width: 4, height: 1)).fill()
                    x += spacing
                }
            }
            if settings.showTrack {
                NSBezierPath(rect: NSRect(x: 0, y: railY, width: stage, height: 1)).fill()
                let spacing = TrainRenderer.sleeperSpacing
                var x = shift.truncatingRemainder(dividingBy: spacing) - spacing
                while x < stage {
                    NSBezierPath(rect: NSRect(x: x, y: railY + 1.6, width: 1.6, height: 1.4)).fill()
                    x += spacing
                }
            }

            // Speed lines trail the car once it is past 45 % of its top speed, longer as it speeds up, always within the
            // room behind it (the item stays narrow in "scenery" motion).
            let share = frame.speed / max(1, frame.topSpeed)
            if settings.showSpeedLines, share > 0.45 {
                primary.withAlphaComponent(0.5).setFill()
                let room: CGFloat = settings.motion == .scenery ? x0 - 0.5 : 11
                let grow = 0.45 + 0.55 * CGFloat(min(1, (share - 0.45) / 0.55))
                for (k, y) in [CGFloat(8), 11.5, 14.5].enumerated() {
                    let drift = (frame.distance + CGFloat(k) * 2).truncatingRemainder(dividingBy: 4) / 4
                    let width = max(1, (room - drift) * grow)
                    NSBezierPath(rect: NSRect(x: x0 - 0.5 - drift - width, y: y, width: width, height: 1)).fill()
                }
            }

            // The car, with its windows cut out.
            ctx.translateBy(x: 0, y: bob)
            body.setFill()
            shape.fills.forEach { $0.fill() }
            ctx.setBlendMode(.destinationOut)
            NSColor.black.setFill()
            shape.cutouts.forEach { $0.fill() }
            ctx.restoreGState()

            // The value in the car, cut out of it (never mirrored).
            if let inside {
                let size = (inside as NSString).size(withAttributes: [.font: insideFont])
                let span = shape.textSpan
                let localX = span.lowerBound + (span.upperBound - span.lowerBound - size.width) / 2
                let x = mirror ? stage - localX - size.width : localX
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: 0, width: stage, height: height))
                ctx.setBlendMode(.destinationOut)
                // Digits centred on their cap height, the baseline on the half-point grid.
                let baseline = ((shape.textY + insideFont.capHeight / 2) * 2).rounded() / 2
                (inside as NSString).draw(at: NSPoint(x: x, y: baseline - insideFont.ascender + bob),
                                          withAttributes: [.font: insideFont, .foregroundColor: NSColor.black])
                ctx.restoreGState()
            }

            // The value beside the train, after the track.
            if let beside, let besideWidth {
                let size = (beside as NSString).size(withAttributes: [.font: besideFont])
                (beside as NSString).draw(at: NSPoint(x: stage + 4 + besideWidth - size.width, y: (height - size.height) / 2),
                                          withAttributes: [.font: besideFont, .foregroundColor: primary])
            }
            return true
        }
        image.isTemplate = template
        image.cacheMode = .never
        return image
    }
}
