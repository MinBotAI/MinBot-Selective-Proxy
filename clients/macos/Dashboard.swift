import SwiftUI

// Keep direction colors independent of connection state and the system accent.
struct TrafficPalette {
    let incoming: Color
    let outgoing: Color
    let rim: Color

    init(_ scheme: ColorScheme) {
        if scheme == .dark {
            incoming = Color(red: 100/255, green: 196/255, blue: 255/255)
            outgoing = Color(red: 192/255, green: 158/255, blue: 255/255)
            rim = Color(white: 0.16)
        } else {
            incoming = Color(red: 0, green: 108/255, blue: 187/255)
            outgoing = Color(red: 119/255, green: 68/255, blue: 207/255)
            rim = .white
        }
    }
}

private struct ActivityRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var spinning = false

    var body: some View {
        Circle().trim(from: 0, to: 0.72)
            .stroke(AngularGradient(colors: [.blue.opacity(0), .blue, .blue], center: .center),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(spinning && !reduced ? 360 : 0))
            .animation(reduced ? nil : .linear(duration: 1).repeatForever(autoreverses: false),
                       value: spinning)
            .onAppear { spinning = true }
    }
}

struct TunnelStatus: View {
    let snapshot: Snapshot
    let pending: String?
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var label: String {
        if pending == "disable" { return "正在断开" }
        if pending != nil { return snapshot.pid == nil ? "正在连接" : "正在切换" }
        if snapshot.pid == nil { return snapshot.status == "未启动" ? "未连接" : snapshot.status }
        return snapshot.interface == nil ? "正在连接" : "已连接"
    }

    private var busy: Bool {
        pending != nil || snapshot.status == "读取中" || (snapshot.pid != nil && snapshot.interface == nil)
    }

    var body: some View {
        let connected = !busy && snapshot.interface != nil && snapshot.pid != nil
        let caption = hovering && !busy ? (connected ? "断开" : "连接") : label
        let light: Color = busy ? .blue : connected ? .green : .gray
        VStack(spacing: 5) {
            Image(systemName: "power")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(light)
                .shadow(color: light.opacity(connected ? 0.26 : 0), radius: 4)
                .frame(height: 28).accessibilityHidden(true)
            Text(caption).font(.system(size: 13, weight: .semibold)).contentTransition(.opacity)
                .accessibilityLabel(label)
                .lineLimit(1).minimumScaleFactor(0.75).frame(width: 70)
        }.frame(width: 90, height: 90)
            .background(Color(nsColor: .controlBackgroundColor), in: Circle())
            .overlay {
                ZStack {
                    Circle().stroke(light.opacity(connected ? 0.72 : 0.2), lineWidth: 2)
                        .shadow(color: light.opacity(connected ? 0.5 : 0), radius: 4)
                    if busy { ActivityRing().transition(.opacity) }
                }.padding(3).accessibilityHidden(true)
            }
            .animation(reduced ? nil : .easeInOut(duration: 0.25), value: label)
            .animation(reduced ? nil : .easeInOut(duration: 0.14), value: hovering)
    }
}

struct PowerStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Binding var hovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .shadow(color: .black.opacity(hovering ? 0.11 : 0.065),
                    radius: configuration.isPressed ? 1 : 5, y: configuration.isPressed ? 1 : 2)
            .scaleEffect(reduced ? 1 : configuration.isPressed ? 0.95 : hovering ? 1.02 : 1)
            .padding(2)
            .contentShape(Circle()).onHover { hovering = $0 }
            .animation(reduced ? nil : .easeOut(duration: 0.14), value: hovering)
            .animation(reduced ? nil : .easeInOut(duration: 0.12), value: configuration.isPressed)
    }
}

// Move each row as a single repeating strip. Extra dots beyond each edge
// lets us wrap the strip at any point without a visible jump.
private struct Flow: NSViewRepresentable {
    let running, reduceMotion: Bool
    let palette: TrafficPalette

    func makeNSView(context: Context) -> Tracks { Tracks(palette: palette) }
    func updateNSView(_ view: Tracks, context: Context) {
        view.configure(running, reduceMotion)
    }

    final class Tracks: NSView {
        private let rails = [CALayer(), CALayer()]
        private let strips = [CALayer(), CALayer()]
        private var active = false
        private var reduced = false
        private var lastWidth: CGFloat = 0
        private var startedAt: CFTimeInterval?
        private let ramp = 0.48

        init(palette: TrafficPalette) {
            super.init(frame: .zero)
            wantsLayer = true
            layer?.masksToBounds = true
            for i in strips.indices {
                let color = NSColor(i == 0 ? palette.incoming : palette.outgoing).cgColor
                let rail = rails[i], strip = strips[i]
                rail.backgroundColor = color
                rail.opacity = 0.1
                strip.anchorPoint = .zero
                strip.opacity = 0
                layer?.addSublayer(rail)
                layer?.addSublayer(strip)
                for _ in 0..<7 {
                    let dot = CALayer()
                    dot.backgroundColor = color
                    dot.cornerRadius = 3
                    dot.bounds = CGRect(x: 0, y: 0, width: 6, height: 6)
                    strip.addSublayer(dot)
                }
            }
        }

        required init?(coder: NSCoder) { nil }

        func configure(_ running: Bool, _ reduceMotion: Bool) {
            guard active != running || reduced != reduceMotion else { return }
            active = running
            reduced = reduceMotion
            updateTracks()
        }

        override func layout() {
            super.layout()
            if bounds.width != lastWidth { updateTracks() }
        }

        private func updateTracks() {
            let width = bounds.width
            guard width > 0 else { return }
            let now = CACurrentMediaTime()
            let pitch = width / 3
            let resizing = lastWidth > 0 && lastWidth != width
            let fraction = startedAt.map { min(1, max(0, (now - $0) / ramp)) } ?? 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            for i in strips.indices {
                let rail = rails[i], strip = strips[i]
                let y: CGFloat = i == 0 ? 17 : 5
                let speed = i == 0 ? -pitch : pitch
                let visible = strip.presentation() ?? strip
                let phase = lastWidth > 0 ? visible.position.x * width / lastWidth : 0
                let x = phase.remainder(dividingBy: pitch)
                let opacity = visible.opacity
                let railOpacity = rail.presentation()?.opacity ?? rail.opacity
                strip.removeAllAnimations()
                rail.removeAllAnimations()
                rail.frame = CGRect(x: 0, y: y-1, width: width, height: 2)
                strip.bounds = CGRect(x: 0, y: 0, width: width, height: 6)
                strip.position = CGPoint(x: reduced ? 0 : x, y: y-3)
                for (j, dot) in (strip.sublayers ?? []).enumerated() {
                    dot.position = CGPoint(x: (CGFloat(j)-1.5)*pitch, y: 3)
                }
                rail.opacity = active ? 0.28 : 0.1
                strip.opacity = active ? 1 : 0
                guard !reduced else { continue }
                if !resizing {
                    for (target, from) in [(strip, opacity), (rail, railOpacity)] {
                        let fade = CABasicAnimation(keyPath: "opacity")
                        fade.fromValue = from
                        fade.toValue = target.opacity
                        fade.duration = ramp
                        fade.preferredFrameRateRange = motionRate
                        target.add(fade, forKey: "fade")
                    }
                }
                let move = CABasicAnimation(keyPath: "position.x")
                move.preferredFrameRateRange = motionRate
                if active {
                    // Offset the linear loop with a decaying correction so its initial
                    // velocity is zero and it reaches cruising speed after the ramp.
                    let offset = resizing ? 0 : speed * ramp / 2
                    move.fromValue = x - offset
                    move.toValue = x - offset + speed
                    move.duration = 1
                    move.repeatCount = .infinity
                    move.timingFunction = CAMediaTimingFunction(name: .linear)
                    let start = CABasicAnimation(keyPath: "transform.translation.x")
                    start.fromValue = offset
                    start.toValue = 0
                    start.duration = ramp
                    start.timingFunction = CAMediaTimingFunction(controlPoints: 1/3, 2/3, 2/3, 1)
                    start.preferredFrameRateRange = motionRate
                    strip.add(start, forKey: "accelerate")
                } else if opacity > 0 {
                    move.fromValue = x + visible.transform.m41
                    move.toValue = x + visible.transform.m41 + speed * fraction * ramp / 2
                    move.duration = ramp
                    move.timingFunction = CAMediaTimingFunction(controlPoints: 1/3, 2/3, 2/3, 1)
                } else { continue }
                strip.add(move, forKey: "travel")
            }
            lastWidth = width
            startedAt = active ? now : nil
        }
    }
}

struct RouteView: View {
    let snapshot: Snapshot
    let node: String?
    let running: Bool
    @Environment(\.colorScheme) private var scheme
    private var palette: TrafficPalette { TrafficPalette(scheme) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            Label("本机", systemImage: "laptopcomputer")
            VStack(spacing: 4) {
                Text(snapshot.connections.map { "\($0) 个连接" } ?? "—")
                    .opacity(snapshot.connections == nil ? 0 : 1)
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .help("这台 Mac 到节点的 TCP 连接数。空闲时可能为 0。")
                Flow(running: running, reduceMotion: reduceMotion, palette: palette)
                    .id(scheme)
                    .frame(height: 22).accessibilityHidden(true)
                Label(snapshot.uptime ?? "—", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .help("本次连接时长").opacity(snapshot.uptime == nil ? 0 : 1)
            }
            VStack(alignment: .trailing, spacing: 3) {
                if node == "142.11.254.133" {
                    HStack(spacing: 5) {
                        Text("🇺🇸").font(.title2).accessibilityLabel("美国")
                        Text("洛杉矶")
                    }
                } else {
                    Label("节点", systemImage: "server.rack")
                }
                Text(node ?? "—").font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }.layoutPriority(1)
        }.font(.headline)
    }
}

private func bytes(_ value: Double) -> String {
    for (scale, unit) in [(1e9, "GB"), (1e6, "MB"), (1e3, "KB")] where value >= scale {
        return String(format: "%.1f %@", value / scale, unit)
    }
    return "\(Int(value)) B"
}

// Use the display's refresh rate for motion without increasing the sampling rate.
extension NSView {
    var motionRate: CAFrameRateRange {
        let hz = Float(max(1, min(120, window?.screen?.maximumFramesPerSecond ?? 60)))
        return CAFrameRateRange(minimum: min(60, hz), maximum: hz, preferred: hz)
    }
}

private struct PlotScale {
    static let transition = Traffic.interval * 0.9
    static let inset: CGFloat = 7
    let limit: Double

    init(_ points: [Traffic.Point]) {
        let peak = points.reduce(1.0) { max($0, $1.down, $1.up) }
        let unit = pow(10.0, floor(log10(peak)))
        limit = max(2, ([1, 1.5, 2, 3, 4, 5, 6, 8, 10].first { $0 * unit >= peak } ?? 10) * unit)
    }

    func height(_ rate: Double, in h: CGFloat) -> CGFloat {
        Self.inset + max(0, h - 2 * Self.inset) * rate / limit
    }
}

// Reuse each trace, gradient and marker. Only rebuild geometry when a sample arrives
// or the viewport changes. Core Animation handles the frames between readings.
private struct History: NSViewRepresentable {
    let points: [Traffic.Point]
    let end: Double
    let moving: Bool
    let reduced: Bool

    let palette: TrafficPalette

    func makeNSView(context: Context) -> Graph { Graph(palette: palette) }
    func updateNSView(_ graph: Graph, context: Context) {
        guard graph.end != end || graph.moving != moving || graph.points.count != points.count else { return }
        if !reduced && (graph.moving != moving || graph.points.isEmpty != points.isEmpty) {
            let dissolve = CATransition()
            dissolve.type = .fade
            dissolve.duration = 0.22
            graph.layer?.add(dissolve, forKey: "history")
        }
        graph.points = points
        graph.end = end
        graph.moving = moving
        graph.needsLayout = true
    }

    final class Trace {
        let line = CAShapeLayer()
        let area = CAGradientLayer()
        let mask = CAShapeLayer()
        let marker = CALayer()
        let download: Bool
        private var lastVertices = [CGPoint]()

        // Preserve the dash phase when old segments leave the 60-second window.
        func trimDashes(to vertices: [CGPoint], continuous: Bool) {
            guard !download else { return }
            defer { lastVertices = vertices }
            guard continuous else { return }
            let removed = lastVertices.count + 1 - vertices.count
            guard removed > 0, removed < lastVertices.count else { return }
            var length = 0.0
            for i in 0..<removed {
                let a = lastVertices[i], b = lastVertices[i+1]
                let dx = (b.x - a.x) / 8
                for j in 1...8 {
                    let dy = (b.y - a.y) * (Self.ease(Double(j)/8) - Self.ease(Double(j-1)/8))
                    length += hypot(dx, dy)
                }
            }
            line.lineDashPhase = (line.lineDashPhase + length).truncatingRemainder(dividingBy: 8)
        }

        init(download: Bool, palette: TrafficPalette) {
            self.download = download
            let color = NSColor(download ? palette.incoming : palette.outgoing)
            line.strokeColor = color.cgColor
            line.fillColor = nil
            line.lineWidth = 2
            line.lineJoin = .round
            line.lineCap = .round
            if !download { line.lineDashPattern = [4, 4] }
            area.colors = [0.32, 0.13, 0.02].map { color.withAlphaComponent($0).cgColor }
            area.mask = mask
            marker.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            marker.cornerRadius = 4
            marker.backgroundColor = color.cgColor
            marker.borderColor = NSColor(palette.rim).cgColor
            marker.borderWidth = 1.4
            marker.shadowColor = color.cgColor
            marker.shadowOffset = .zero
            marker.shadowOpacity = 0.55
            marker.shadowRadius = 3
        }

        private func paths(_ vertices: [CGPoint]) -> (stroke: CGPath, fill: CGPath) {
            let path = CGMutablePath()
            guard let first = vertices.first, let last = vertices.last else { return (path, path) }
            path.move(to: first)
            for (a, b) in zip(vertices, vertices.dropFirst()) {
                let third = (b.x - a.x) / 3
                path.addCurve(to: b, control1: CGPoint(x: a.x + third, y: a.y),
                              control2: CGPoint(x: b.x - third, y: b.y))
            }
            let stroke = path.copy()!
            path.addLine(to: CGPoint(x: last.x, y: PlotScale.inset))
            path.addLine(to: CGPoint(x: first.x, y: PlotScale.inset))
            path.closeSubpath()
            return (stroke, path)
        }

        func draw(_ vertices: [CGPoint], bounds: CGRect, slide: CABasicAnimation?, previous: [CGPoint]?) {
            marker.isHidden = vertices.isEmpty
            marker.removeAnimation(forKey: "follow")
            line.removeAnimation(forKey: "range")
            mask.removeAnimation(forKey: "range")
            guard let last = vertices.last else {
                line.path = nil
                mask.path = nil
                return
            }
            line.frame = bounds
            area.frame = bounds
            mask.frame = bounds
            let target = paths(vertices)
            line.path = target.stroke
            mask.path = target.fill
            marker.position = last
            guard let slide, vertices.count > 1 else { return }

            // Morph matching path elements instead of stretching the entire layer.
            // This keeps stroke widths and endpoint radii constant at any scale.
            if let previous {
                let source = paths(previous)
                for (layer, path) in [(line, source.stroke), (mask, source.fill)] {
                    let morph = CABasicAnimation(keyPath: "path")
                    morph.fromValue = path
                    morph.toValue = layer.path
                    morph.duration = PlotScale.transition
                    morph.beginTime = slide.beginTime
                    morph.timingFunction = Self.smooth
                    morph.preferredFrameRateRange = slide.preferredFrameRateRange
                    layer.add(morph, forKey: "range")
                }
            }
            let start = vertices[vertices.count-2].y
            let old = previous?[vertices.count-2].y ?? start
            let follow = CAKeyframeAnimation(keyPath: "position.y")
            // The last Bézier segment scrolls into view while the axis changes.
            // Sample the same cubic for the marker, without a per-frame redraw.
            let frames = Int(ceil(slide.duration * 120))
            follow.values = (0...frames).map { index -> Double in
                let t = Double(index) / Double(frames)
                let zoom = min(1, t * slide.duration / PlotScale.transition)
                let y = old + (start - old) * Self.ease(zoom)
                return y + (last.y - y) * Self.ease(t)
            }
            follow.duration = slide.duration
            follow.beginTime = slide.beginTime
            follow.preferredFrameRateRange = slide.preferredFrameRateRange
            marker.add(follow, forKey: "follow")
        }

        private static let smooth = CAMediaTimingFunction(controlPoints: 1/3, 0, 2/3, 1)
        private static func ease(_ t: Double) -> Double { t*t*(3-2*t) }
    }

    final class Graph: NSView {
        var points = [Traffic.Point]()
        var end = 0.0
        var moving = false
        private let chart = CALayer()
        private let viewport = CALayer()
        private var previousScale: PlotScale?
        private var previousEnd: Double?
        private let traces: [Trace]

        init(palette: TrafficPalette) {
            traces = [true, false].map { Trace(download: $0, palette: palette) }
            super.init(frame: .zero)
            wantsLayer = true
            viewport.masksToBounds = true
            layer?.addSublayer(viewport)
            viewport.addSublayer(chart)
            for trace in traces { chart.addSublayer(trace.area) }
            for trace in traces {
                chart.addSublayer(trace.line)
                layer?.addSublayer(trace.marker)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            chart.removeAnimation(forKey: "scroll")
            let w = max(0, bounds.width - PlotScale.inset)
            viewport.frame = CGRect(x: 0, y: 0, width: w, height: bounds.height)
            chart.frame = viewport.bounds
            let scale = PlotScale(points)
            let oldScale = previousScale
            let continuous = previousEnd != nil && previousEnd == points.dropLast().last?.time
            previousScale = points.isEmpty ? nil : scale
            previousEnd = end
            var slide: CABasicAnimation?
            if moving, points.count > 1 {
                let interval = end - points[points.count - 2].time
                let shift = CABasicAnimation(keyPath: "transform.translation.x")
                shift.fromValue = w * interval / 60
                shift.toValue = 0
                shift.duration = Traffic.interval
                shift.beginTime = end
                shift.timingFunction = CAMediaTimingFunction(name: .linear)
                shift.preferredFrameRateRange = motionRate
                chart.add(shift, forKey: "scroll")
                slide = shift
            }
            for trace in traces {
                let vertices = points.map { p in
                    CGPoint(x: w * (1 - (end - p.time)/60),
                            y: scale.height(trace.download ? p.down : p.up, in: bounds.height))
                }
                var previous: [CGPoint]?
                if continuous, slide != nil, let oldScale, oldScale.limit != scale.limit {
                    // Only the historical samples belong to the outgoing scale.
                    // The incoming point can be orders of magnitude larger.
                    var source = vertices
                    for i in points.indices.dropLast() {
                        let rate = trace.download ? points[i].down : points[i].up
                        source[i].y = oldScale.height(rate, in: bounds.height)
                    }
                    previous = source
                }
                trace.trimDashes(to: vertices, continuous: continuous)
                trace.draw(vertices, bounds: viewport.bounds, slide: slide, previous: previous)
            }
        }
    }
}

struct TrafficChart: View {
    let snapshot: Snapshot
    let traffic: Traffic
    let plotHeight: CGFloat
    @Environment(\.colorScheme) private var scheme
    private var palette: TrafficPalette { TrafficPalette(scheme) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: CGFloat?
    @State private var frozen: [Traffic.Point]?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 20) {
                rate(true)
                Divider().frame(height: 32)
                rate(false)
            }
            plot.frame(height: plotHeight)
                .onChange(of: traffic.points.isEmpty) { empty in
                    if empty { frozen = nil; hover = nil }
                }
            HStack {
                Text("60 秒前")
                Spacer()
                Text("45 秒")
                Spacer()
                Text("30 秒")
                Spacer()
                Text("15 秒")
                Spacer()
                Text(frozen == nil ? "现在" : "已暂停")
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.leading, 56)
        }.padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private func axisLabel(_ text: String) -> some View {
        ZStack(alignment: .trailing) {
            Text(text).id(text)
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.09)),
                    removal: .opacity.animation(.easeIn(duration: 0.12))
                ))
        }.animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: text)
    }

    private func rate(_ down: Bool) -> some View {
        let color = down ? palette.incoming : palette.outgoing
        let total = down ? snapshot.down : snapshot.up
        let speed = traffic.points.last.map { down ? $0.down : $0.up }
        return HStack(spacing: 8) {
            Image(systemName: down ? "arrow.down.circle.fill" : "arrow.up.circle.fill")
                .font(.title2).foregroundStyle(color)
            Text(down ? "下载" : "上传").font(.callout).foregroundStyle(.secondary)
            Text(speed.map { bytes($0) + "/s" } ?? "—")
                .font(.system(size: 19, weight: .semibold, design: .rounded))
            Spacer(minLength: 0)
            Text(total.map { "累计 " + bytes(Double($0)) } ?? "")
                .font(.caption).foregroundStyle(.secondary)
        }.help("包括通过隧道的直连和代理流量。")
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            .transaction { $0.animation = nil }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var plot: some View {
        let samples = frozen ?? traffic.points
        let now = samples.last?.time ?? 0
        let scale = PlotScale(samples)
        return HStack(spacing: 10) {
            VStack(alignment: .trailing) {
                axisLabel(bytes(scale.limit) + "/s")
                Spacer()
                axisLabel(bytes(scale.limit/2) + "/s")
                Spacer()
                Text("0")
            }.font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 66, alignment: .trailing).opacity(samples.isEmpty ? 0 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: samples.isEmpty)
            GeometryReader { geo in
                let w = geo.size.width - PlotScale.inset, h = geo.size.height
                let x: (Traffic.Point) -> CGFloat = { w * (1 - (now - $0.time)/60) }
                ZStack {
                    Canvas { ctx, _ in
                        for i in 0...4 {
                            var grid = Path()
                            let y = scale.height(Double(i) * scale.limit / 4, in: h)
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: w, y: y))
                            ctx.stroke(grid, with: .color(.secondary.opacity(i == 4 ? 0.24 : 0.16)),
                                       style: StrokeStyle(lineWidth: 0.8, dash: i == 4 ? [] : [3, 4]))
                            var tick = Path()
                            let at = w * Double(i) / 4
                            tick.move(to: CGPoint(x: at, y: PlotScale.inset))
                            tick.addLine(to: CGPoint(x: at, y: h - PlotScale.inset))
                            ctx.stroke(tick, with: .color(.secondary.opacity(0.09)), lineWidth: 0.7)
                        }
                    }
                    History(points: samples, end: now, moving: !reduceMotion && frozen == nil, reduced: reduceMotion, palette: palette)
                    .id(scheme)
                        .allowsHitTesting(false)
                    if samples.isEmpty {
                        Text(snapshot.interface == nil ? "暂无流量" : "正在测量网速…").foregroundStyle(.secondary)
                    } else if let hover, let p = samples.filter({ x($0) >= 0 }).min(by: {
                        abs(x($0)-hover) < abs(x($1)-hover)
                    }), abs(x(p)-hover) < w/24 {
                        Rectangle().fill(.secondary.opacity(0.45)).frame(width: 1).position(x: x(p), y: h/2)
                        ForEach([true, false], id: \.self) { down in
                            Circle().fill(down ? palette.incoming : palette.outgoing).frame(width: 8, height: 8)
                                .overlay(Circle().stroke(palette.rim, lineWidth: 1.4))
                                .position(x: x(p), y: h-scale.height(down ? p.down : p.up, in: h))
                        }
                        HStack(spacing: 10) {
                            Text("\(Int((traffic.points.last?.time ?? now)-p.time)) 秒前")
                            Text("↓ \(bytes(p.down))/s").foregroundStyle(palette.incoming)
                            Text("↑ \(bytes(p.up))/s").foregroundStyle(palette.outgoing)
                        }.font(.caption.weight(.medium).monospacedDigit())
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                            .position(x: min(w-136, max(136, x(p))), y: max(p.down,p.up) > scale.limit*0.6 ? h-16 : 16)
                    }
                }.animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hover == nil)
                .contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let location) = phase, !traffic.points.isEmpty {
                        if frozen == nil { frozen = traffic.points }
                        hover = location.x
                    } else {
                        hover = nil
                        frozen = nil
                    }
                }
            }
        }.accessibilityLabel("最近 60 秒隧道流量")
    }
}
