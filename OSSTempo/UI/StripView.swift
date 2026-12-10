//
//  StripView.swift
//  OSSTempo
//
//  The hero strip: a thin renderer over VisualizerModel. Draws 144 faint dots,
//  the per-mode reference dots, an animated comet (driven by StrokeKinematics),
//  and a draggable amber reach handle. The handle is the reach control — a drag
//  within its grab radius enters preview on first movement; taps elsewhere are
//  ignored (no accidental reach change). Respects Reduce Motion.
//

import SwiftUI

struct StripView: View {
    let settings: TempoSettings
    let control: Control
    let reachDragActive: Bool
    let onReachBegin: () -> Void
    let onReachChange: (Int) -> Void
    let onReachEnd: () -> Void
    let onReachAdjust: (Int) -> Void   // VoiceOver: atomic ±1 commit (no drag state)
    var railsLit: Bool = true
    var tailLeds: Int                  // comet tail the stick is drawing (no default, same reason as `flipped`)
    /// Mirror the drawn strip end-for-end, matching a stick running in the reversed orientation.
    /// Applies to EVERY band: the app can only ever read the connected stick's orientation
    /// (followers go BLE-quiet while synced), and drawing some bands mirrored and others not would
    /// assert that the others are definitely unmirrored — which the app does not know — while also
    /// breaking the one thing stacked strips exist to say, that a set moves in lockstep.
    var flipped: Bool             // no default: a missing orientation is a silently wrong picture,
                                  // not a missing convenience, so make it a compile error
    var stickCount: Int = 1            // set size (followers + 1). >1 stacks N SYNCED strips so a paired
                                       // set reads as multiple sticks even though they animate identically.

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cycleStart: Date = .now
    @State private var dragging = false
    @State private var dragRejected = false

    private static let ledCount = StrokeKinematics.ledCount
    private static let grabRadius: CGFloat = 20
    private static let rowHeight: CGFloat = 84    // single-stick height (kept identical → one-stick app unchanged)

    /// How many strip rows to draw (clamped for layout; the user only has a couple of sticks).
    private var stickRows: Int { max(1, min(stickCount, 5)) }

    private var visualizerMode: VisualizerMode {
        VisualizerModel.mode(control: control, reduceMotion: reduceMotion, settings)
    }

    var body: some View {
        VStack(spacing: 12) {
            strip
            legend
            reachReadout
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stickRows > 1 ? "Stroke visualizer for \(stickRows) sticks and reach control"
                                          : "Stroke visualizer and reach control")
        .accessibilityValue(VisualizerModel.accessibilitySummary(settings, control, flipped: flipped))
        .accessibilityIdentifier(A11yID.reachHandle)
        .accessibilityAdjustableAction { direction in
            // Atomic ±1 commit — never enters the drag-disable/preview state, so a
            // VoiceOver adjust can't strand mode/transport or leave control in preview.
            let next = (direction == .increment ? settings.active.reachLeds + 1 : settings.active.reachLeds - 1)
                .clamped(to: Param.reachLeds.clampRange)
            onReachAdjust(next)
        }
        .onChange(of: control) { _, _ in cycleStart = .now }   // reset phase only on run-state change
        .onChange(of: reachDragActive) { _, active in
            if !active { dragging = false; dragRejected = false }   // safety-net teardown resets local drag state
        }
    }

    // MARK: Strip canvas

    // Per-stick vertical band. One stick keeps the original 84 pt; each extra stick adds a fixed band
    // so the rows never crowd — the canvas grows with the set instead of squeezing.
    private static let bandHeight: CGFloat = 46

    private var strip: some View {
        let n = stickRows
        let stripHeight: CGFloat = n == 1 ? Self.rowHeight : Self.bandHeight * CGFloat(n)
        return GeometryReader { geo in
            let bandH = geo.size.height / Double(n)
            let primaryMidY = bandH * 0.5              // the top band is the interactive (reach-handle) stick
            ZStack {
                if case .animate = visualizerMode {
                    TimelineView(.animation) { timeline in
                        Canvas { ctx, size in
                            let elapsed = timeline.date.timeIntervalSince(cycleStart)
                            drawSticks(ctx, size, comet: elapsed, rows: n)
                        }
                    }
                } else {
                    Canvas { ctx, size in drawSticks(ctx, size, comet: nil, rows: n) }
                }
                reachHandle(width: geo.size.width, midY: primaryMidY)
            }
            .contentShape(.rect)
            .gesture(reachGesture(width: geo.size.width))
        }
        .frame(height: stripHeight)
        .padding(.vertical, 6)
        .background(Theme.base.opacity(0.6), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline, lineWidth: 1))
    }

    /// Draw `rows` identical strips (a synced set moves in lockstep), one per vertical band. Each band
    /// gets a faint divider above it (except the first) so the rows read as separate sticks.
    private func drawSticks(_ ctx: GraphicsContext, _ size: CGSize, comet elapsed: TimeInterval?, rows: Int) {
        let bandH = size.height / Double(rows)
        for i in 0..<rows {
            if i > 0 {   // hairline separator between sticks
                let y = bandH * Double(i)
                ctx.stroke(Path { p in p.move(to: CGPoint(x: 10, y: y)); p.addLine(to: CGPoint(x: size.width - 10, y: y)) },
                           with: .color(Theme.hairline.opacity(0.5)), lineWidth: 0.5)
            }
            draw(ctx, size, comet: elapsed, midY: bandH * (Double(i) + 0.5))
        }
    }

    /// All index↔position arithmetic, including the flip, lives in the pure `StripGeometry`
    /// (Domain) so it is unit-testable without standing up a View.
    private var geo: StripGeometry { StripGeometry(flipped: flipped) }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, comet elapsed: TimeInterval?, midY: Double) {
        // Faint dot bed: the unlit LEDs. With the stick off it is all there is to draw.
        let stickOff: Bool = { if case .dark = visualizerMode { return true } else { return false } }()
        for i in 0..<Self.ledCount {
            let x = size.width * Double(i) / Double(Self.ledCount - 1)
            ctx.fill(circle(x, midY, 1.1), with: .color(Theme.comet.opacity(stickOff ? 0.06 : 0.10)))
        }
        if stickOff { return }

        // Reference dots (the rails). Skipped in staticBall; while animating they mirror the
        // device's railsLit toggle (hidden when off). The purple aim2 dot is exempt: the
        // firmware draws it independent of railsLit, so we match that here.
        let animating = (elapsed != nil)
        let railsVisible = !animating || railsLit
        let showRefs: Bool = { if case .staticBall = visualizerMode { return false } else { return true } }()
        if showRefs {
            for dot in VisualizerModel.referenceDots(settings) where railsVisible || dot.role == .aim2 {
                let x = size.width * geo.xFrac(ledFromCenter: Double(dot.ledFromCenter))
                ctx.fill(circle(x, midY, 4), with: .color(color(for: dot.role)))
            }
        } else {
            ctx.fill(circle(size.width * 0.5, midY, 3), with: .color(Theme.green.opacity(0.5)))
        }

        guard let elapsed else { return }

        // Comet, clipped to the active segment's bounds (mirrors the firmware bounding). The whole
        // composition lives in StripGeometry so the LED-space contract is enforced where it is
        // chosen — see that type's header for the three ways doing it here would break when mirrored.
        // It is empty during the get-ready countdown, apart from the rolling-start approach.
        for dot in geo.cometDots(at: elapsed, settings, tailLeds: tailLeds, width: Double(size.width)) {
            ctx.fill(circle(dot.x, midY, dot.radius), with: .color(Theme.comet.opacity(dot.opacity)))
        }

        // During the get-ready countdown the comet rests at center; pulse the green impact instead.
        let cycle = StrokeKinematics.cycleDuration(settings)
        let tt = cycle > 0 ? elapsed.truncatingRemainder(dividingBy: cycle) : 0
        guard tt < StrokeKinematics.getReadyDuration(settings) else { return }
        if StrokeKinematics.isLeadIn(at: elapsed, settings) {
            // Rolling start: the ball is drawn last and solid, so it stays green as the comet
            // passes through it (the firmware repaints the ball LED over the comet the same way).
            ctx.fill(circle(size.width * 0.5, midY, 5), with: .color(Theme.base))
            ctx.fill(circle(size.width * 0.5, midY, 5), with: .color(Theme.green))
        } else {
            let level = sin((tt - tt.rounded(.down)) * .pi)   // smooth 0→1→0 each second
            ctx.fill(circle(size.width * 0.5, midY, 5),
                     with: .color(Theme.green.opacity(0.25 + 0.75 * level)))
        }
    }

    private func color(for role: RefDot.Role) -> Color {
        switch role {
        case .impact: return Theme.green
        case .top: return Theme.amber
        case .extentNear, .extentFar: return Theme.red
        case .aim2: return Theme.purple
        }
    }

    private func circle(_ x: Double, _ y: Double, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    // MARK: Reach handle

    private func reachHandle(width: CGFloat, midY: Double) -> some View {
        let x = width * geo.handleXFrac(reachLeds: settings.active.reachLeds)
        // Stopped: dimmed. Off: fainter still, but kept, because reach can be set on a dark stick.
        let strength: Double = control == .off ? 0.3 : (control == .idle ? 0.5 : 1)
        return Circle()
            .stroke(Theme.amber.opacity(strength), lineWidth: 2.5)
            .background(Circle().fill(Theme.amber.opacity(dragging ? 0.3 : 0.12)))
            .frame(width: 26, height: 26)
            .position(x: x, y: midY)
            .allowsHitTesting(false)   // hit-testing handled by the strip-wide gesture
    }

    private func ledFromX(_ x: CGFloat, width: CGFloat) -> Int {
        geo.reachLed(fromX: Double(x), width: Double(width), fallback: settings.active.reachLeds)
    }

    private func reachGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { g in
                if !dragging && !dragRejected {
                    let handleX = width * geo.handleXFrac(reachLeds: settings.active.reachLeds)
                    if abs(g.startLocation.x - handleX) <= Self.grabRadius {
                        dragging = true
                        onReachBegin()
                    } else {
                        dragRejected = true
                        return
                    }
                }
                guard dragging else { return }
                onReachChange(ledFromX(g.location.x, width: width))
            }
            .onEnded { g in
                if dragging {
                    onReachChange(ledFromX(g.location.x, width: width))
                    onReachEnd()
                }
                dragging = false
                dragRejected = false
            }
    }

    // MARK: Legend & readout

    private var legend: some View {
        HStack(spacing: 16) {
            legendItem(Theme.green, "Impact")
            legendItem(Theme.amber, "Top of backswing")
            if settings.mode == .full {
                legendItem(Theme.red, "Full extent")
            }
        }
        .font(.caption2)
        .foregroundStyle(Theme.textSecondary)
    }

    private func legendItem(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
        }
    }

    private var reachReadout: some View {
        let cm = Int((Double(settings.active.reachLeds) * StrokeKinematics.cmPerLed).rounded())
        return HStack(spacing: 6) {
            Text("Reach")
                .font(Fonts.label(.footnote, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text("\(settings.active.reachLeds) LEDs")
                .font(Fonts.readout(15))
                .foregroundStyle(Theme.amber)
                .monospacedDigit()
            Text("≈ \(cm) cm")
                .font(Fonts.readoutRegular(13))
                .foregroundStyle(Theme.textSecondary)
                .monospacedDigit()
            if control == .preview {
                Text("· aiming")
                    .font(.caption2).foregroundStyle(Theme.amber.opacity(0.8))
                    .accessibilityIdentifier(A11yID.previewIndicator)
            }
            if control == .off {
                Text("· stick off")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier(A11yID.offIndicator)
            }
        }
    }
}
