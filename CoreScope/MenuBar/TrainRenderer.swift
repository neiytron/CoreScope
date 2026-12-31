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
        /// The widest value to expect (such as "000W"). The car is sized to `text`, but the image to this, so a longer
        /// or shorter value never resizes the status item (see `image`).
        var widestText: String?
        /// Width the car is sized to while it eases from one value's length to the next; nil fits `text` at once.
        var valueWidth: CGFloat?
        var accent: NSColor
    }

    /// Font size of the menu bar items (the value text follows it).
    var fontSize: CGFloat = 12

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
        // Half points: whole pixels on a Retina display, and no more slack than that around the value.
        ceil((s as NSString).size(withAttributes: [.font: font]).width * 2) / 2
    }

    /// Width the car makes for a value riding in it.
    func insideWidth(of text: String) -> CGFloat { textWidth(text, insideFont) }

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

    /// Clear space on each side of a value in the car.
    private static let valuePadding: CGFloat = 2

    /// `valueWidth`: width of the value riding in the car, which is exactly as long as that needs.
    private func car(_ style: TrainSettings.Style, x: CGFloat, valueWidth: CGFloat?) -> Car {
        switch style {
        case .shinkansen: return shinkansen(x: x, valueWidth: valueWidth)
        case .local: return local(x: x, valueWidth: valueWidth)
        }
    }

    /// Bullet train lead car: flat roof, then a long smooth slope down to a low rounded tip.
    private func shinkansen(x: CGFloat, valueWidth: CGFloat?) -> Car {
        let top: CGFloat = 7, bottom: CGFloat = 16.5, nose: CGFloat = 13
        // The windshield reaches 1 pt back into the cabin.
        let pad = Self.valuePadding
        let cabin = valueWidth.map { $0 + 2 * pad + 1 } ?? 12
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
        return Car(length: length, fills: [body], cutouts: cutouts, textSpan: (x + pad)...(noseStart - 1 - pad), textY: (top + bottom) / 2)
    }

    /// Local diesel railcar: a boxy body with an upright front, a door, square windows, bogies and a roof unit.
    private func local(x: CGFloat, valueWidth: CGFloat?) -> Car {
        let top: CGFloat = 5.5, bottom: CGFloat = 16
        // From the front: 7 pt of cab and door; the rest is the value's, or the windows'.
        let pad = Self.valuePadding
        let length = valueWidth.map { $0 + 2 * pad + 7 } ?? 21.5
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
                   textSpan: (x + pad)...(end - 7 - pad), textY: (top + bottom) / 2)
    }

    // MARK: Frame

    func image(_ settings: TrainSettings, frame: Frame, dark: Bool) -> NSImage {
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
        // The car fits the value now; the image fits the widest value. When a status item changes width, the menu bar
        // first pushes it aside and then slides it back, so the item keeps one width and only the car in it changes:
        // its front stays where it is and its tail grows or shrinks over the track.
        func room(_ text: String, _ font: NSFont) -> CGFloat {
            max(textWidth(text, font), frame.widestText.map { textWidth($0, font) } ?? 0)
        }
        let insideWidth = inside.map { frame.valueWidth ?? textWidth($0, insideFont) }
        let besideWidth = beside.map { room($0, besideFont) }
        let length = car(settings.style, x: 0, valueWidth: insideWidth).length
        let maxLength = car(settings.style, x: 0, valueWidth: inside.map { room($0, insideFont) }).length
        let stage: CGFloat = settings.motion == .scenery
            ? margin + maxLength + (settings.showSpeedLines ? trail : margin)
            : max(CGFloat(settings.stageWidth), maxLength + 10)
        let total = stage + (besideWidth.map { $0 + 4 } ?? 0)
        // The train sits still in "scenery" motion (room for the speed lines behind it); otherwise it enters at the
        // near end and leaves at the far one, starting from the middle so a standing train is in view. The run is
        // measured with the longest car, or a new length would make a passing train jump.
        let front: CGFloat = settings.motion == .scenery
            ? stage - margin
            : (frame.distance + maxLength + (stage - maxLength) / 2).truncatingRemainder(dividingBy: stage + maxLength)
        let x0 = front - length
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
                let room: CGFloat = settings.motion == .scenery ? trail - 0.5 : 11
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

            // The value in the car, cut out of it (never mirrored). It keeps its place behind the cab, and the tail makes
            // room for it.
            if let inside {
                let size = (inside as NSString).size(withAttributes: [.font: insideFont])
                let localX = shape.textSpan.upperBound - size.width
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

            // The value beside the train, right after the track; the slack of a short value stays at the outer end.
            if let beside {
                let size = (beside as NSString).size(withAttributes: [.font: besideFont])
                (beside as NSString).draw(at: NSPoint(x: stage + 4, y: (height - size.height) / 2),
                                          withAttributes: [.font: besideFont, .foregroundColor: primary])
            }
            return true
        }
        image.isTemplate = template
        image.cacheMode = .never
        return image
    }
}
