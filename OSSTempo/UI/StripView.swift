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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cycleStart: Date = .now
    @State private var dragging = false
    @State private var dragRejected = false

    private static let ledCount = StrokeKinematics.ledCount
    private static let grabRadius: CGFloat = 20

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
        .accessibilityLabel("Stroke visualizer and reach control")
        .accessibilityValue(VisualizerModel.accessibilitySummary(settings, control))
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

    private var strip: some View {
        GeometryReader { geo in
            ZStack {
                if case .animate = visualizerMode {
                    TimelineView(.animation) { timeline in
                        Canvas { ctx, size in
                            let elapsed = timeline.date.timeIntervalSince(cycleStart)
                            draw(ctx, size, comet: elapsed)
                        }
                    }
                } else {
                    Canvas { ctx, size in draw(ctx, size, comet: nil) }
                }
                reachHandle(width: geo.size.width, height: geo.size.height)
            }
            .contentShape(.rect)
            .gesture(reachGesture(width: geo.size.width))
        }
        .frame(height: 84)
        .padding(.vertical, 6)
        .background(Theme.base.opacity(0.6), in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.hairline, lineWidth: 1))
    }

    private func xFrac(ledFromCenter: Double) -> Double {
        0.5 + ledFromCenter / Double(Self.ledCount - 1)
    }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize, comet elapsed: TimeInterval?) {
        let midY = size.height / 2
        // Faint dot bed.
        for i in 0..<Self.ledCount {
            let x = size.width * Double(i) / Double(Self.ledCount - 1)
            ctx.fill(circle(x, midY, 1.1), with: .color(Theme.comet.opacity(0.10)))
        }

        // Reference dots (the rails). Skipped in staticBall; while animating they mirror the
        // device's railsLit toggle (hidden when off). The purple aim2 dot is exempt: the
        // firmware draws it independent of railsLit, so we match that here.
        let animating = (elapsed != nil)
        let railsVisible = !animating || railsLit
        let showRefs: Bool = { if case .staticBall = visualizerMode { return false } else { return true } }()
        if showRefs {
            for dot in VisualizerModel.referenceDots(settings) where railsVisible || dot.role == .aim2 {
                let x = size.width * xFrac(ledFromCenter: Double(dot.ledFromCenter))
                ctx.fill(circle(x, midY, 4), with: .color(color(for: dot.role)))
            }
        } else {
            ctx.fill(circle(size.width * 0.5, midY, 3), with: .color(Theme.green.opacity(0.5)))
        }

        guard let elapsed else { return }

        // During the get-ready countdown the comet rests at center; pulse the green impact instead.
        let cycle = StrokeKinematics.cycleDuration(settings)
        let tt = cycle > 0 ? elapsed.truncatingRemainder(dividingBy: cycle) : 0
        if tt < StrokeKinematics.getReadyDuration(settings) {
            let level = sin((tt - tt.rounded(.down)) * .pi)   // smooth 0→1→0 each second
            ctx.fill(circle(size.width * 0.5, midY, 5),
                     with: .color(Theme.green.opacity(0.25 + 0.75 * level)))
            return
        }

        // Comet, clipped to the active segment's bounds (mirrors the firmware bounding).
        let p = StrokeKinematics.position(at: elapsed, settings)
        let pPrev = StrokeKinematics.position(at: elapsed - 0.02, settings)
        let dir: Double = p >= pPrev ? 1 : -1
        let bounds = StrokeKinematics.cometBounds(at: elapsed, settings)
        let loX = size.width * xFrac(ledFromCenter: bounds.lo * StrokeKinematics.half)
        let hiX = size.width * xFrac(ledFromCenter: bounds.hi * StrokeKinematics.half)
        let headX = size.width * xFrac(ledFromCenter: p * StrokeKinematics.half)
        let step = size.width / Double(Self.ledCount - 1)
        for k in 0..<6 {
            let x = headX - dir * Double(k) * step * 1.2
            guard x >= loX - 1 && x <= hiX + 1 else { continue }   // bound the comet to the rails
            let r = 3.5 - Double(k) * 0.45
            guard r > 0 else { continue }
            ctx.fill(circle(x, midY, r), with: .color(Theme.comet.opacity(1 - Double(k) * 0.16)))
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

    private func reachHandle(width: CGFloat, height: CGFloat) -> some View {
        let x = width * xFrac(ledFromCenter: Double(settings.active.reachLeds))
        let dim = (control == .idle)
        return Circle()
            .stroke(Theme.amber.opacity(dim ? 0.5 : 1), lineWidth: 2.5)
            .background(Circle().fill(Theme.amber.opacity(dragging ? 0.3 : 0.12)))
            .frame(width: 26, height: 26)
            .position(x: x, y: height / 2)
            .allowsHitTesting(false)   // hit-testing handled by the strip-wide gesture
    }

    private func ledFromX(_ x: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return settings.active.reachLeds }
        let ledFromCenter = (Double(x / width) - 0.5) * Double(Self.ledCount - 1)
        return Int(ledFromCenter.rounded()).clamped(to: Param.reachLeds.clampRange)
    }

    private func reachGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { g in
                if !dragging && !dragRejected {
                    let handleX = width * xFrac(ledFromCenter: Double(settings.active.reachLeds))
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
        }
    }
}
