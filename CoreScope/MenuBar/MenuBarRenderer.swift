import AppKit

struct MenuBarRenderData {
    var text: String
    var secondText: String?
    /// SF Symbols drawn before the two lines of a dual item (network arrows).
    var firstSymbol: String?
    var secondSymbol: String?
    var fraction: Double?
    var fractions: [Double]?
    var history: [Double] = []
    var history2: [Double]?
    var accent: NSColor
    var accent2: NSColor?
    var level: Double?
}

/// Converts the latest snapshot into what a menu bar item needs.
enum MenuBarDataSource {
    static func data(for item: MenuBarItemConfig, store: MonitorStore) -> MenuBarRenderData {
        let s = store.snapshot
        let history = store.history
        let points = max(8, Int(item.graphWidth / 2))
        func hist(_ key: String, _ scale: (Double) -> Double) -> [Double] {
            history.lastValues(key, count: points).map { $0.isFinite ? min(1, max(0, scale($0))) : .nan }
        }
        func autoHist(_ key: String, floor: Double) -> [Double] {
            let values = history.lastValues(key, count: points)
            let top = max(floor, values.filter(\.isFinite).max() ?? floor)
            return values.map { $0.isFinite ? min(1, max(0, $0 / top)) : .nan }
        }
        func runningMax(_ key: String, floor: Double) -> Double {
            max(floor, history.lastValues(key, count: 300).filter(\.isFinite).max() ?? floor)
        }
        let tempScale: (Double) -> Double = { ($0 - 20) / 90 }
        let percent: (Double?) -> String = { v in v.map { String(format: "%.0f%%", $0 * 100) } ?? Fmt.dash }

        switch item.metric {
        case .cpuUsage:
            let v = s.cpu.total.total
            return MenuBarRenderData(text: percent(v), fraction: v, history: hist(MetricKey.cpuTotal) { $0 / 100 },
                                     accent: MetricColor.cpu.ns, level: v)
        case .cpuCores:
            let order = orderedClusters(store.info.clusters).flatMap(\.coreIDs)
            let byID = Dictionary(uniqueKeysWithValues: s.cpu.cores.map { ($0.id, $0.load.total) })
            let fractions = order.isEmpty ? s.cpu.cores.map(\.load.total) : order.compactMap { byID[$0] }
            return MenuBarRenderData(text: percent(s.cpu.total.total), fractions: fractions, accent: MetricColor.cpu.ns,
                                     level: s.cpu.total.total)
        case .cpuTemp, .cpuTempMax:
            let t = item.metric == .cpuTemp ? s.cpu.temperatureAvg : s.cpu.temperatureMax
            let key = item.metric == .cpuTemp ? MetricKey.cpuTempAvg : MetricKey.cpuTempMax
            return MenuBarRenderData(text: Fmt.temperatureCompact(t), fraction: t.map(tempScale),
                                     history: hist(key, tempScale), accent: .systemOrange,
                                     level: LevelColor.temperatureFraction(t))
        case .cpuPower:
            let w = s.power.cpu
            let top = runningMax(MetricKey.cpuPower, floor: 5)
            return MenuBarRenderData(text: Fmt.powerCompact(w), fraction: w.map { $0 / top },
                                     history: autoHist(MetricKey.cpuPower, floor: 5), accent: MetricColor.cpu.ns,
                                     level: w.map { $0 / top })
        case .cpuFreqP, .cpuFreqE:
            let kind: CoreKind = item.metric == .cpuFreqP ? .performance : .efficiency
            let cluster = s.cpu.clusters.first { $0.kind == kind }
            let topo = store.info.clusters.first { $0.kind == kind }
            let maxMHz = topo?.maxMHz ?? 4000
            return MenuBarRenderData(text: Fmt.frequencyCompact(cluster?.frequency?.mhz),
                                     fraction: (cluster?.frequency?.mhz).map { $0 / maxMHz },
                                     history: hist(MetricKey.clusterFreq(topo?.id ?? "")) { $0 / maxMHz },
                                     accent: MetricColor.cluster(kind).ns,
                                     level: (cluster?.frequency?.mhz).map { $0 / maxMHz })
        case .gpuUsage:
            let v = s.gpu.utilization
            return MenuBarRenderData(text: percent(v), fraction: v, history: hist(MetricKey.gpuUtil) { $0 / 100 },
                                     accent: MetricColor.gpu.ns, level: v)
        case .gpuTemp:
            let t = s.gpu.temperatureAvg
            return MenuBarRenderData(text: Fmt.temperatureCompact(t), fraction: t.map(tempScale),
                                     history: hist(MetricKey.gpuTempAvg, tempScale), accent: .systemOrange,
                                     level: LevelColor.temperatureFraction(t))
        case .gpuPower:
            let w = s.power.gpu
            let top = runningMax(MetricKey.gpuPower, floor: 3)
            return MenuBarRenderData(text: Fmt.powerCompact(w), fraction: w.map { $0 / top },
                                     history: autoHist(MetricKey.gpuPower, floor: 3), accent: MetricColor.gpu.ns,
                                     level: w.map { $0 / top })
        case .gpuFreq:
            let maxMHz = store.info.gpuFrequenciesMHz.max() ?? 1500
            let mhz = s.gpu.frequency?.mhz
            return MenuBarRenderData(text: Fmt.frequencyCompact(mhz), fraction: mhz.map { $0 / maxMHz },
                                     history: hist(MetricKey.gpuFreq) { $0 / maxMHz }, accent: MetricColor.gpu.ns,
                                     level: mhz.map { $0 / maxMHz })
        case .memoryUsage:
            let v = s.memory.usedFraction
            return MenuBarRenderData(text: percent(v), fraction: v, history: hist(MetricKey.memUsedPct) { $0 / 100 },
                                     accent: MetricColor.memoryApp.ns, level: v)
        case .memoryUsed:
            let gb = Double(s.memory.used) / 1_073_741_824
            return MenuBarRenderData(text: String(format: "%.1fG", gb), fraction: s.memory.usedFraction,
                                     history: hist(MetricKey.memUsedPct) { $0 / 100 }, accent: MetricColor.memoryApp.ns,
                                     level: s.memory.usedFraction)
        case .memoryPressure:
            let pressure = s.memory.availablePercent.map { (100 - $0) / 100 }
            let level: Double = s.memory.pressureLevel >= 4 ? 1 : s.memory.pressureLevel >= 2 ? 0.85 : min(0.5, pressure ?? 0)
            return MenuBarRenderData(text: percent(pressure), fraction: pressure,
                                     history: hist(MetricKey.memPressurePct) { $0 / 100 }, accent: MetricColor.memoryApp.ns,
                                     level: level)
        case .swapUsed:
            let gb = Double(s.memory.swapUsed) / 1_073_741_824
            let total = max(1, Double(s.memory.swapTotal))
            return MenuBarRenderData(text: String(format: "%.1fG", gb), fraction: Double(s.memory.swapUsed) / total,
                                     history: autoHist(MetricKey.swapUsed, floor: 1_073_741_824), accent: MetricColor.swap.ns,
                                     level: Double(s.memory.swapUsed) / total)
        case .systemPower, .packagePower:
            let w = item.metric == .systemPower ? s.power.systemTotal : s.power.package
            let key = item.metric == .systemPower ? MetricKey.powerSystem : MetricKey.powerPackage
            let top = runningMax(key, floor: 10)
            return MenuBarRenderData(text: Fmt.powerCompact(w), fraction: w.map { $0 / top },
                                     history: autoHist(key, floor: 10), accent: .systemOrange,
                                     level: w.map { $0 / top })
        case .fanSpeed:
            let fan = s.fans.max { ($0.rpm ?? 0) < ($1.rpm ?? 0) }
            let maxRPM = fan?.maxRPM ?? 6000
            return MenuBarRenderData(text: fan?.rpm.map { String(format: "%.0f", $0) } ?? Fmt.dash, fraction: fan?.fraction,
                                     history: hist(MetricKey.fan(fan?.id ?? 0)) { $0 / maxRPM }, accent: MetricColor.fan.ns,
                                     level: fan?.fraction)
        case .networkDown, .networkUp:
            let down = item.metric == .networkDown
            let rate = down ? s.network.rxRate : s.network.txRate
            let key = down ? MetricKey.netRx : MetricKey.netTx
            return MenuBarRenderData(text: Fmt.rateCompact(rate), history: autoHist(key, floor: 64 * 1024),
                                     accent: down ? MetricColor.received.ns : MetricColor.sent.ns)
        case .network:
            return MenuBarRenderData(text: Fmt.rateCompact(s.network.txRate), secondText: Fmt.rateCompact(s.network.rxRate),
                                     firstSymbol: "arrow.up", secondSymbol: "arrow.down",
                                     history: autoHist(MetricKey.netRx, floor: 64 * 1024),
                                     history2: autoHist(MetricKey.netTx, floor: 64 * 1024),
                                     accent: MetricColor.received.ns, accent2: MetricColor.sent.ns)
        case .diskRead, .diskWrite:
            let read = item.metric == .diskRead
            let rate = read ? s.disk.readRate : s.disk.writeRate
            let key = read ? MetricKey.diskRead : MetricKey.diskWrite
            return MenuBarRenderData(text: Fmt.rateCompact(rate), history: autoHist(key, floor: 1024 * 1024),
                                     accent: read ? MetricColor.received.ns : MetricColor.sent.ns)
        case .disk:
            return MenuBarRenderData(text: "R " + Fmt.rateCompact(s.disk.readRate), secondText: "W " + Fmt.rateCompact(s.disk.writeRate),
                                     history: autoHist(MetricKey.diskRead, floor: 1024 * 1024),
                                     history2: autoHist(MetricKey.diskWrite, floor: 1024 * 1024),
                                     accent: MetricColor.received.ns, accent2: MetricColor.sent.ns)
        case .battery:
            let v = s.battery?.percent
            return MenuBarRenderData(text: percent(v), fraction: v, history: hist(MetricKey.batteryPercent) { $0 / 100 },
                                     accent: .systemGreen, level: v.map { 1 - $0 })
        case .sensor:
            let sensor = item.sensorID.flatMap { store.sensor($0) }
            let key = MetricKey.sensor(item.sensorID ?? "")
            let kind = sensor?.kind ?? .temperature
            var text = Fmt.dash
            if let v = sensor?.value {
                switch kind {
                case .temperature: text = Fmt.temperatureCompact(v)
                case .power: text = Fmt.powerCompact(v)
                case .voltage: text = String(format: "%.2fV", v)
                case .current: text = String(format: "%.2fA", v)
                case .fan: text = String(format: "%.0f", v)
                }
            }
            let isTemp = kind == .temperature
            return MenuBarRenderData(text: text,
                                     fraction: sensor.map { isTemp ? tempScale($0.value) : $0.value / runningMax(key, floor: 1) },
                                     history: isTemp ? hist(key, tempScale) : autoHist(key, floor: 1),
                                     accent: isTemp ? .systemOrange : MetricColor.total.ns,
                                     level: isTemp ? LevelColor.temperatureFraction(sensor?.value) : nil)
        }
    }
}

/// Colors used to draw one status item image.
struct MenuBarInk {
    let primary: NSColor
    let secondary: NSColor
    let track: NSColor
    let isTemplate: Bool

    /// All-monochrome items are template images: AppKit tints them for the menu bar,
    /// handles highlight, inactive displays and Increase Contrast.
    static let template = MenuBarInk(primary: .black, secondary: NSColor.black.withAlphaComponent(0.55),
                                     track: NSColor.black.withAlphaComponent(0.2), isTemplate: true)

    /// Colored items cannot be templates; draw in explicit white/black for the bar's appearance.
    static func explicit(dark: Bool) -> MenuBarInk {
        let base: NSColor = dark ? .white : .black
        return MenuBarInk(primary: base, secondary: base.withAlphaComponent(0.6), track: base.withAlphaComponent(0.2), isTemplate: false)
    }
}

/// Draws menu bar items into a single image.
final class MenuBarRenderer {
    /// Text widths depend on it, so the remembered widths start over when it changes.
    var fontSize: CGFloat = 12 { didSet { if fontSize != oldValue { slots.removeAll() } } }
    var spacing: CGFloat = 6
    /// Width each text slot keeps. A slot grows as soon as a value needs more room and shrinks only after a minute of
    /// narrower values, then to the widest of those values, so the item neither jitters as digits change nor keeps
    /// room for values it rarely shows.
    private var slots: [String: (width: CGFloat, narrowSince: Date?, recent: CGFloat)] = [:]

    private var height: CGFloat { NSStatusBar.system.thickness }
    private var valueFont: NSFont { .monospacedDigitSystemFont(ofSize: fontSize, weight: .medium) }
    private var stackedValueFont: NSFont { .monospacedDigitSystemFont(ofSize: fontSize - 1.5, weight: .semibold) }
    private var stackedLabelFont: NSFont { .systemFont(ofSize: max(8, fontSize - 4), weight: .semibold) }
    private var inlineLabelFont: NSFont { .systemFont(ofSize: fontSize - 2, weight: .medium) }
    private var dualFont: NSFont { .monospacedDigitSystemFont(ofSize: max(9, fontSize - 3), weight: .semibold) }

    private struct Piece {
        let width: CGFloat
        let draw: (CGFloat) -> Void
    }

    static func needsTemplate(_ items: [MenuBarItemConfig]) -> Bool {
        items.allSatisfy { $0.colorMode == .monochrome }
    }

    func image(for entries: [(MenuBarItemConfig, MenuBarRenderData)], dark: Bool) -> NSImage {
        let ink: MenuBarInk = MenuBarRenderer.needsTemplate(entries.map(\.0)) ? .template : .explicit(dark: dark)
        let pieces = entries.map { piece(for: $0.0, data: $0.1, ink: ink) }
        // No margin of our own: the menu bar already keeps 8 pt on either side of every item.
        let total = pieces.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, pieces.count - 1))
        let image = NSImage(size: NSSize(width: max(total, 8), height: height), flipped: true) { _ in
            var x: CGFloat = 0
            for piece in pieces {
                piece.draw(x)
                x += piece.width + self.spacing
            }
            return true
        }
        image.isTemplate = ink.isTemplate
        image.cacheMode = .never
        return image
    }

    private func textWidth(_ string: String, font: NSFont) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }

    private func slot(_ key: String, needed: CGFloat) -> CGFloat {
        let now = Date()
        var memory = slots[key] ?? (needed, nil, 0)
        if needed >= memory.width {
            memory = (needed, nil, 0)
        } else if let since = memory.narrowSince {
            memory.recent = max(memory.recent, needed)
            if now.timeIntervalSince(since) >= 60 { memory = (memory.recent, nil, 0) }
        } else {
            memory.narrowSince = now
            memory.recent = needed
        }
        slots[key] = memory
        return memory.width
    }

    private func drawText(_ string: String, font: NSFont, color: NSColor, x: CGFloat, width: CGFloat, centerY: CGFloat,
                          alignRight: Bool = true, center: Bool = false) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (string as NSString).size(withAttributes: attributes)
        let originX = center ? x + (width - size.width) / 2 : alignRight ? x + width - size.width : x
        (string as NSString).draw(at: NSPoint(x: originX, y: centerY - size.height / 2), withAttributes: attributes)
    }

    private func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .semibold) -> NSImage? {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        return image.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) ?? image
    }

    private func drawSymbol(_ image: NSImage, color: NSColor, at origin: NSPoint) {
        image.tinted(color).draw(in: NSRect(origin: origin, size: image.size))
    }

    private func itemColor(_ item: MenuBarItemConfig, _ data: MenuBarRenderData, ink: MenuBarInk) -> NSColor {
        switch item.colorMode {
        case .monochrome: return ink.primary
        case .accent: return data.accent
        case .threshold: return LevelColor.ns(data.level ?? 0)
        }
    }

    private func piece(for item: MenuBarItemConfig, data: MenuBarRenderData, ink: MenuBarInk) -> Piece {
        let color = itemColor(item, data, ink: ink)
        let hasVisual = item.style != .text
        let showText = !hasVisual || item.showValue
        let textColor: NSColor = item.colorMode == .threshold || (!hasVisual && item.colorMode == .accent) ? color : ink.primary
        let mid = height / 2
        var parts: [(CGFloat, (CGFloat) -> Void)] = []
        let gap: CGFloat = 4

        // Leading label or icon
        let labelMode = item.metric.isDual && item.labelMode == .stacked ? MenuBarLabelMode.inline : item.labelMode
        if labelMode == .icon, let icon = symbol(item.metric.symbol, pointSize: fontSize) {
            let iconColor = item.colorMode == .monochrome ? ink.primary : color
            parts.append((ceil(icon.size.width), { x in
                self.drawSymbol(icon, color: iconColor, at: NSPoint(x: x, y: mid - icon.size.height / 2))
            }))
        } else if labelMode == .inline {
            let label = item.label
            let w = textWidth(label, font: inlineLabelFont)
            parts.append((w, { x in
                self.drawText(label, font: self.inlineLabelFont, color: ink.secondary, x: x, width: w, centerY: mid, alignRight: false)
            }))
        }

        // Visual
        let visualHeight: CGFloat = min(16, height - 6)
        switch item.style {
        case .graph:
            let w = CGFloat(item.graphWidth)
            parts.append((w, { x in
                let rect = NSRect(x: x, y: mid - visualHeight / 2, width: w, height: visualHeight)
                let monochrome = item.colorMode == .monochrome
                self.drawGraph(rect: rect, values: data.history,
                               color: item.colorMode == .threshold ? color : monochrome ? ink.primary : data.accent,
                               second: data.history2,
                               secondColor: monochrome ? ink.secondary : (data.accent2 ?? data.accent), ink: ink)
            }))
        case .bar:
            if let fractions = data.fractions, !fractions.isEmpty {
                let barW: CGFloat = 3, barGap: CGFloat = 1.5
                let w = CGFloat(fractions.count) * barW + CGFloat(fractions.count - 1) * barGap
                parts.append((w, { x in
                    for (i, f) in fractions.enumerated() {
                        let rect = NSRect(x: x + CGFloat(i) * (barW + barGap), y: mid - visualHeight / 2, width: barW, height: visualHeight)
                        let c: NSColor = item.colorMode == .threshold ? LevelColor.ns(f) : item.colorMode == .accent ? data.accent : ink.primary
                        self.drawBar(rect: rect, fraction: f, color: c, track: ink.track)
                    }
                }))
            } else {
                let w: CGFloat = 5
                parts.append((w, { x in
                    self.drawBar(rect: NSRect(x: x, y: mid - visualHeight / 2, width: w, height: visualHeight),
                                 fraction: data.fraction ?? 0, color: color, track: ink.track)
                }))
            }
        case .ring:
            let d: CGFloat = min(15, height - 7)
            parts.append((d, { x in
                self.drawRing(rect: NSRect(x: x, y: mid - d / 2, width: d, height: d), fraction: data.fraction ?? 0,
                              color: color, track: ink.track)
            }))
        case .text:
            break
        }

        // Text block
        if showText {
            if let second = data.secondText {
                let arrow = data.firstSymbol.flatMap { symbol($0, pointSize: max(7, fontSize - 4), weight: .bold) }
                let arrowWidth = arrow.map { ceil($0.size.width) + 2 } ?? 0
                let textW = slot("\(item.id.uuidString).dual",
                                 needed: max(textWidth(data.text, font: dualFont), textWidth(second, font: dualFont)))
                parts.append((arrowWidth + textW, { x in
                    let monochrome = item.colorMode == .monochrome
                    let c1: NSColor = monochrome ? ink.primary : data.accent2 ?? ink.primary
                    let c2: NSColor = monochrome ? ink.primary : data.accent
                    let lineY1 = mid - 5, lineY2 = mid + 5
                    if let first = data.firstSymbol.flatMap({ self.symbol($0, pointSize: max(7, self.fontSize - 4), weight: .bold) }) {
                        self.drawSymbol(first, color: monochrome ? ink.secondary : c1, at: NSPoint(x: x, y: lineY1 - first.size.height / 2))
                    }
                    if let secondArrow = data.secondSymbol.flatMap({ self.symbol($0, pointSize: max(7, self.fontSize - 4), weight: .bold) }) {
                        self.drawSymbol(secondArrow, color: monochrome ? ink.secondary : c2, at: NSPoint(x: x, y: lineY2 - secondArrow.size.height / 2))
                    }
                    self.drawText(data.text, font: self.dualFont, color: c1, x: x + arrowWidth, width: textW, centerY: lineY1)
                    self.drawText(second, font: self.dualFont, color: c2, x: x + arrowWidth, width: textW, centerY: lineY2)
                }))
            } else if labelMode == .stacked {
                let label = item.label
                let valueW = slot("\(item.id.uuidString).stacked", needed: textWidth(data.text, font: stackedValueFont))
                let w = max(valueW, textWidth(label, font: stackedLabelFont))
                parts.append((w, { x in
                    self.drawText(label, font: self.stackedLabelFont, color: ink.secondary, x: x, width: w, centerY: mid - 5.5, center: true)
                    self.drawText(data.text, font: self.stackedValueFont, color: textColor, x: x, width: w, centerY: mid + 4, center: true)
                }))
            } else {
                let w = slot("\(item.id.uuidString).value", needed: textWidth(data.text, font: valueFont))
                parts.append((w, { x in
                    self.drawText(data.text, font: self.valueFont, color: textColor, x: x, width: w, centerY: mid)
                }))
            }
        } else if labelMode == .stacked {
            let label = item.label
            let w = textWidth(label, font: stackedLabelFont)
            parts.insert((w, { x in
                self.drawText(label, font: self.stackedLabelFont, color: ink.secondary, x: x, width: w, centerY: mid, alignRight: false)
            }), at: 0)
        }

        let width = parts.reduce(0) { $0 + $1.0 } + gap * CGFloat(max(0, parts.count - 1))
        return Piece(width: width) { x in
            var cursor = x
            for part in parts {
                part.1(cursor)
                cursor += part.0 + gap
            }
        }
    }

    private func drawGraph(rect: NSRect, values: [Double], color: NSColor, second: [Double]?, secondColor: NSColor, ink: MenuBarInk) {
        let background = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        ink.track.withAlphaComponent(ink.track.alphaComponent * 0.6).setFill()
        background.fill()
        NSGraphicsContext.saveGraphicsState()
        background.addClip()
        func plot(_ values: [Double], color: NSColor, fill: Bool) {
            guard values.count > 1 else { return }
            let step = rect.width / CGFloat(values.count - 1)
            let line = NSBezierPath()
            var started = false
            var firstX = rect.minX, lastX = rect.minX
            for (i, v) in values.enumerated() where v.isFinite {
                let p = NSPoint(x: rect.minX + CGFloat(i) * step, y: rect.maxY - CGFloat(v) * (rect.height - 2) - 1)
                if !started { line.move(to: p); firstX = p.x; started = true } else { line.line(to: p) }
                lastX = p.x
            }
            guard started else { return }
            if fill {
                let area = line.copy() as! NSBezierPath
                area.line(to: NSPoint(x: lastX, y: rect.maxY))
                area.line(to: NSPoint(x: firstX, y: rect.maxY))
                area.close()
                color.withAlphaComponent(0.3).setFill()
                area.fill()
            }
            color.setStroke()
            line.lineWidth = 1.1
            line.lineJoinStyle = .round
            line.stroke()
        }
        plot(values, color: color, fill: true)
        if let second { plot(second, color: secondColor, fill: false) }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawBar(rect: NSRect, fraction: Double, color: NSColor, track: NSColor) {
        track.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
        let f = CGFloat(min(1, max(0, fraction)))
        guard f > 0.005 else { return }
        let filled = NSRect(x: rect.minX, y: rect.maxY - rect.height * f, width: rect.width, height: rect.height * f)
        color.setFill()
        NSBezierPath(roundedRect: filled, xRadius: 1, yRadius: 1).fill()
    }

    private func drawRing(rect: NSRect, fraction: Double, color: NSColor, track: NSColor) {
        let lineWidth: CGFloat = 2.4
        let inset = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
        let trackPath = NSBezierPath(ovalIn: inset)
        trackPath.lineWidth = lineWidth
        track.setStroke()
        trackPath.stroke()
        let f = CGFloat(min(1, max(0, fraction)))
        guard f > 0.005 else { return }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: inset.midX, y: inset.midY), radius: inset.width / 2,
                      startAngle: -90, endAngle: -90 + 360 * f, clockwise: false)
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .butt
        color.setStroke()
        arc.stroke()
    }
}

extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        let image = self.copy() as! NSImage
        image.lockFocus()
        color.set()
        NSRect(origin: .zero, size: image.size).fill(using: .sourceAtop)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }
}
