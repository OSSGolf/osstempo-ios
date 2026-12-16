//
//  StripView.swift
//  OSSTempo
//
//  The hero strip: a thin renderer over VisualizerModel and StripGeometry. Draws 144 faint dots,
//  the per-mode reference dots, an animated comet (driven by StrokeKinematics; in the swing modes the
//  stick's own frame, with its swept span), and a draggable amber handle. The handle is the putt's
//  reach control and the swing modes' swing-length control — a drag within its grab radius enters
//  preview on first movement; taps elsewhere are ignored (no accidental change). Respects Reduce Motion.
//  What it draws and says is decided by the pure `StripFrame` below and by StripGeometry.
//

import SwiftUI

/// The strip's words and its markers at an instant: pure, so they are unit-tested.
nonisolated enum StripFrame {
    /// The strip's VoiceOver label: what it shows, and what its adjustable action sets.
    static func accessibilityLabel(rows: Int, _ s: TempoSettings) -> String {
        let control = s.mode.isSwing ? "swing-length control" : "reach control"
        return rows > 1 ? "Stroke visualizer for \(rows) sticks and \(control)" : "Stroke visualizer and \(control)"
    }

    /// The legend under the strip, in marker order: the putt's ball and top; the swing modes' ball,
    /// top, the red strip ends (shaft parallel, back and through) and the purple aiming dot, as on the
    /// web page, which lists it in every swing mode.
    static func legend(_ mode: Mode) -> [(role: RefDot.Role, label: String)] {
        switch mode {
        case .putt: return [(.impact, "Impact"), (.top, "Top of backswing")]
        case .full, .wedge:
            return [(.impact, "Ball"), (.top, "Top of backswing"), (.extentNear, "Shaft parallel to the ground"), (.aim2, "Aiming dot")]
        }
    }

    /// The swing modes' readout: "Swing 268°" and where the top lands, "top of backswing 26 LEDs past
    /// the ball". LEDs only: the swing strip is a scale drawing, so centimetres would mislead.
    static func swingReadout(_ s: TempoSettings) -> (value: String, words: String) {
        let swing = StrokeKinematics.clampSwing(s.active.swingDeg)
        return ("\(swing)°", VisualizerModel.swingTopWords(swing))
    }

    /// Whether the handle can be dragged: not past 270 degrees, nor in a swing mode on a stick that
    /// cannot set the swing length (`swingReason`, AppState.swingReason).
    static func handleEnabled(_ s: TempoSettings, swingReason: String?) -> Bool {
        StripGeometry.handleDraggable(s) && !(s.mode.isSwing && swingReason != nil)
    }

    /// Why the handle does not move, when it does not: the stick cannot set the swing length, or a
    /// swing past 270 degrees.
    static func dragHint(_ s: TempoSettings, swingReason: String?) -> String? {
        if s.mode.isSwing, let swingReason { return swingReason }
        return StripGeometry.handleDraggable(s) ? nil : "Use the slider for swings past 270°"
    }

    /// The line under a swing mode's strip: how big the drawing is. Nil in a putt.
    static func scaleLine(_ mode: Mode) -> String? {
        switch mode {
        case .putt: return nil
        case .full:  return "Full swing is drawn to scale: about a third of life size for a driver, half for a wedge."
        case .wedge: return "Wedge shots are drawn to scale, about half of life size."
        }
    }

    /// The markers drawn at the animation's clock `t` while the stroke runs. A swing mode shows the
    /// stick's frame for that instant, whose time is the start of its 8 ms grid slot, so the purple
    /// aiming dot appears with the comet's frame, never a few ms ahead of it; the putt's are still.
    /// The rest gap begins on the raw clock, as on the stick, which lights an enabled dot all through it.
    static func markers(at t: TimeInterval, _ s: TempoSettings) -> [RefDot] {
        let cycle = StrokeKinematics.cycleDuration(s)
        guard s.mode.isSwing, cycle > 0 else { return VisualizerModel.referenceDots(s) }
        var tt = t.truncatingRemainder(dividingBy: cycle)
        if tt < 0 { tt += cycle }
        if Int64((tt * 1e9).rounded()) >= Int64(StrokeKinematics.cycleMs(s)) * 1_000_000 {
            return VisualizerModel.referenceDots(s)
        }
        return VisualizerModel.referenceDots(s, atMs: gridMs(tt))
    }

    /// What the get-ready countdown shows at the animation's clock `t`.
    struct Gates: Equatable {
        var countdown: Bool     // the countdown is on: no comet, apart from the rolling start's
        var leadIn: Bool        // the rolling start's comet is on its way in: the ball is drawn over it
        var level: Double       // the green pulse, 0 to 1 and back each second
    }

    /// The countdown's gates at the animation's clock `t`: in a swing mode at the grid time the comet
    /// is drawn at, as the stick reads them; in the putt at `t`.
    static func gates(at t: TimeInterval, _ s: TempoSettings) -> Gates {
        let cycle = StrokeKinematics.cycleDuration(s)
        var tt = cycle > 0 ? t.truncatingRemainder(dividingBy: cycle) : 0
        var at = t
        if s.mode.isSwing, cycle > 0 {
            if tt < 0 { tt += cycle }
            tt = gridMs(tt) / 1000
            at = tt
        }
        return Gates(countdown: tt < StrokeKinematics.getReadyDuration(s),
                     leadIn: StrokeKinematics.isLeadIn(at: at, s),
                     level: sin((tt - tt.rounded(.down)) * .pi))
    }

    /// The start, in ms, of the stick's 8 ms frame slot that holds cycle time `tt` (seconds).
    private static func gridMs(_ tt: TimeInterval) -> Double {
        let frameNs = Int64(StripGeometry.frameMs) * 1_000_000
        let slot = Int64((tt * 1e9).rounded()) / frameNs              // whole ns, so a slot's start is exact
        return Double(slot * Int64(StripGeometry.frameMs))
    }
}

/// The time of the last displayed frame, for the next frame's swept span. A reference the Canvas
/// reads and replaces as it draws, so drawing never mutates observed state.
private final class FrameClock {
    var last: TimeInterval?
}

struct StripView: View {
    let settings: TempoSettings
    let control: Control
    let reachDragActive: Bool
    let onReachBegin: () -> Void       // the handle's drag starts (the reach, or a swing mode's swing length)
    let onReachChange: (Double) -> Void   // the drag's position, as a fraction of the strip's width
    let onReachEnd: () -> Void
    let onReachAdjust: (Bool) -> Void  // VoiceOver: one atomic step up (true) or down (no drag state)
    var swingReason: String? = nil     // AppState.swingReason: why a swing mode's handle is held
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
    @Environment(\.scenePhase) private var scenePhase
    @State private var cycleStart: Date = .now
    @State private var dragging = false
    @State private var dragRejected = false
    @State private var frameClock = FrameClock()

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
        .accessibilityLabel(StripFrame.accessibilityLabel(rows: stickRows, settings))
        .accessibilityValue(VisualizerModel.accessibilitySummary(settings, control, flipped: flipped))
        .accessibilityIdentifier(A11yID.reachHandle)
        .accessibilityHint(StripFrame.dragHint(settings, swingReason: swingReason) ?? "")
        .accessibilityAdjustableAction { direction in
            // One atomic step (StripGeometry.handleStep: the reach by 1, the swing by 5, clamped) —
            // never enters the drag-disable/preview state, so a VoiceOver adjust can't strand
            // mode/transport or leave control in preview.
            onReachAdjust(direction == .increment)
        }
        .onChange(of: control) { _, _ in cycleStart = .now; frameClock.last = nil }   // reset phase only on run-state change
        // The span covers the time since the last displayed frame; after a jump it starts again.
        .onChange(of: settings) { _, _ in frameClock.last = nil }
        .onChange(of: scenePhase) { _, _ in frameClock.last = nil }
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
                            let sweep = StripGeometry.sweptSpan(from: frameClock.last ?? elapsed, to: elapsed, settings)
                            frameClock.last = elapsed
                            drawSticks(ctx, size, comet: elapsed, sweep: sweep, rows: n)
                        }
                    }
                } else {
                    Canvas { ctx, size in drawSticks(ctx, size, comet: nil, sweep: nil, rows: n) }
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
    /// `sweep` is the swing modes' frame for `elapsed` (one per displayed frame, shared by every band).
    private func drawSticks(_ ctx: GraphicsContext, _ size: CGSize, comet elapsed: TimeInterval?,
                            sweep: StripGeometry.Sweep?, rows: Int) {
        let bandH = size.height / Double(rows)
        for i in 0..<rows {
            if i > 0 {   // hairline separator between sticks
                let y = bandH * Double(i)
                ctx.stroke(Path { p in p.move(to: CGPoint(x: 10, y: y)); p.addLine(to: CGPoint(x: size.width - 10, y: y)) },
                           with: .color(Theme.hairline.opacity(0.5)), lineWidth: 0.5)
            }
            draw(ctx, size, comet: elapsed, sweep: sweep, midY: bandH * (Double(i) + 0.5))
        }
    }

    /// All index↔position arithmetic, including the flip, lives in the pure `StripGeometry`
    /// (Domain) so it is unit-testable without standing up a View.
    private var geo: StripGeometry { StripGeometry(flipped: flipped) }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, comet elapsed: TimeInterval?,
                      sweep: StripGeometry.Sweep?, midY: Double) {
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
            let dots = elapsed.map { StripFrame.markers(at: $0, settings) } ?? VisualizerModel.referenceDots(settings)
            for dot in dots where railsVisible || dot.role == .aim2 {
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
        // It is empty during the get-ready countdown, apart from the rolling-start approach. A swing
        // mode draws the stick's frame: the swept span, then the head and its tail over it.
        let width = Double(size.width)
        let comet: [StripGeometry.DrawnDot]
        if settings.mode.isSwing {
            let span = sweep.map { geo.spanDots($0, width: width) } ?? []
            comet = span + (sweep.map { geo.cometDots($0, tailLeds: tailLeds, width: width) } ?? [])
        } else {
            comet = geo.cometDots(at: elapsed, settings, tailLeds: tailLeds, width: width)
        }
        for dot in comet {
            ctx.fill(circle(dot.x, midY, dot.radius), with: .color(Theme.comet.opacity(dot.opacity)))
        }

        // During the get-ready countdown the comet rests at center; pulse the green impact instead.
        let gates = StripFrame.gates(at: elapsed, settings)
        guard gates.countdown else { return }
        if gates.leadIn {
            // Rolling start: the ball is drawn last and solid, so it stays green as the comet
            // passes through it (the firmware repaints the ball LED over the comet the same way).
            ctx.fill(circle(size.width * 0.5, midY, 5), with: .color(Theme.base))
            ctx.fill(circle(size.width * 0.5, midY, 5), with: .color(Theme.green))
        } else {
            ctx.fill(circle(size.width * 0.5, midY, 5),
                     with: .color(Theme.green.opacity(0.25 + 0.75 * gates.level)))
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

    // MARK: The handle (the putt's reach, a swing mode's swing length)

    private func reachHandle(width: CGFloat, midY: Double) -> some View {
        let x = width * geo.handleXFrac(settings)
        // Stopped: dimmed. Off: fainter still, but kept, because reach can be set on a dark stick.
        let strength: Double = control == .off ? 0.3 : (control == .idle ? 0.5 : 1)
        return Circle()
            .stroke(Theme.amber.opacity(strength), lineWidth: 2.5)
            .background(Circle().fill(Theme.amber.opacity(dragging ? 0.3 : 0.12)))
            .frame(width: 26, height: 26)
            .position(x: x, y: midY)
            .allowsHitTesting(false)   // hit-testing handled by the strip-wide gesture
    }

    private func reachGesture(width: CGFloat) -> some Gesture {
        // Positions go out as fractions of the width; the controller maps them (StripGeometry).
        let frac = { (x: CGFloat) in width > 0 ? Double(x / width) : 0.5 }
        return DragGesture(minimumDistance: 3)
            .onChanged { g in
                if !dragging && !dragRejected {
                    let handleX = width * geo.handleXFrac(settings)
                    if abs(g.startLocation.x - handleX) <= Self.grabRadius, StripFrame.handleEnabled(settings, swingReason: swingReason) {
                        dragging = true
                        onReachBegin()
                    } else {
                        dragRejected = true
                        return
                    }
                }
                guard dragging else { return }
                onReachChange(frac(g.location.x))
            }
            .onEnded { g in
                if dragging {
                    onReachChange(frac(g.location.x))
                    onReachEnd()
                }
                dragging = false
                dragRejected = false
            }
    }

    // MARK: Legend & readout

    private var legend: some View {
        HStack(spacing: 16) {
            ForEach(StripFrame.legend(settings.mode), id: \.label) { legendItem(color(for: $0.role), $0.label) }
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

    /// The putt's reach, or a swing mode's swing length and where its top lands (with, past 270°,
    /// why the handle does not move). It hosts the preview and off indicators in every mode.
    private var reachReadout: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                if settings.mode.isSwing { swingReadout } else { puttReadout }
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
            if let hint = StripFrame.dragHint(settings, swingReason: swingReason) {
                Text(hint).font(.caption2).foregroundStyle(Theme.textSecondary)
            }
        }
    }

    @ViewBuilder private var swingReadout: some View {
        let readout = StripFrame.swingReadout(settings)
        Text("Swing")
            .font(Fonts.label(.footnote, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
        Text(readout.value)
            .font(Fonts.readout(15))
            .foregroundStyle(Theme.amber)
            .monospacedDigit()
        Text("· " + readout.words)
            .font(Fonts.readoutRegular(13))
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder private var puttReadout: some View {
        let cm = Int((Double(settings.active.reachLeds) * StrokeKinematics.cmPerLed).rounded())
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
    }
}
