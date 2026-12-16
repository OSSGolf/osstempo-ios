//
//  StripGlyph.swift
//  OSSTempo
//
//  A tiny non-interactive LED-strip legend drawn in the same visual language as the
//  hero StripView (green impact, amber aim, red extents, white comet). Each tunable
//  row shows the glyph for its aspect so a value reads as "this part of that strip".
//  Static by design: ten looping animations would be motion noise, so the glyph
//  highlights the segment/effect once and the hero strip does the live motion.
//

import SwiftUI

/// What a glyph illustrates. Positions come from the caller (reach / mode) so the
/// green + amber dots line up with the real strip.
nonisolated enum StripAspect: Equatable {
    case backswing          // center -> amber
    case downswing          // amber -> center
    case followThrough      // center -> far side
    case release            // downswing segment with an accelerating tail
    case topHold            // pause parked at the top
    case getReady           // ball pulses at center
    case finishHold         // finish position held
    case rest               // dark strip
    case brightness         // the strip at the current brightness
    case rails              // impact + aim dots lit
    case aimDot             // purple weight-shift dot on the follow side
}

struct StripGlyph: View {
    let aspect: StripAspect
    /// Amber (top-of-backswing) position as a fraction of the strip width (`amberFrac(amberLed:)`).
    var amberFrac: Double = 0.80
    /// Where the through-swing comes to rest, as a fraction of the strip width (`finishFrac(_:)`).
    var finishFrac: Double = 0.20
    /// Mirror the glyph with the hero strip. These are little pictures of the same 144-LED layout,
    /// drawn in the same visual language and sitting on the same screen — so if the strip above
    /// runs right-to-left and these still run left-to-right, they contradict each other.
    var flipped: Bool
    /// Show the red full-extent dots at the ends (full-swing mode).
    var showExtent: Bool = false
    /// 0...1 dim for the brightness aspect.
    var brightnessFrac: Double = 1

    private static let bedDots = 31

    /// Amber's unmirrored position for its absolute LED (`VisualizerModel.amberLed`: the reach behind
    /// the ball in a putt, the swing's top in a full swing, which can sit past the ball), drawn where
    /// the hero strip draws the amber dot. Shared by every caller so the mapping is written once, and
    /// kept clear of the very ends so the marker stays visible at a strip end.
    static func amberFrac(amberLed: Int) -> Double {
        let ball = StrokeKinematics.ledCount / 2
        return min(max(StripGeometry(flipped: false).xFrac(ledFromCenter: Double(amberLed - ball)), 0.03), 0.97)
    }

    /// The finish's unmirrored position, where the stroke's own kinematics put it: for a full swing the
    /// shaft's turn after impact, B = min(90, S), so `W·sin B` past the ball (the far strip end from
    /// shaft parallel on); for a putt `puttFinishLeds` past the ball (the tour finish 1.78× the reach,
    /// on LED 0 once shortened; the reach for the other styles). Kept clear of the very end, as amber is.
    static func finishFrac(_ s: TempoSettings) -> Double {
        let b = Double(min(90, StrokeKinematics.clampSwing(s.active.swingDeg)))
        let leds = s.mode == .full ? StrokeKinematics.swingW * sin(b * .pi / 180) : StrokeKinematics.puttFinishLeds(s)
        return min(max(StripGeometry(flipped: false).xFrac(ledFromCenter: -leds), 0.03), 0.5)
    }

    var body: some View {
        Canvas { ctx, size in draw(ctx, size) }
            .frame(height: 20)
            .accessibilityHidden(true)   // the caption carries the meaning for VoiceOver
    }

    /// Amber's drawn position. Every other landmark is expressed relative to this or to centre,
    /// so mirroring here mirrors the whole glyph — arrows, bars and hold marks included.
    private var amber: Double { flipped ? 1 - amberFrac : amberFrac }
    private var followFrac: Double { flipped ? 1 - finishFrac : finishFrac }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let midY = size.height / 2
        // The brightness glyph dims its whole strip with the value; rest is a dim strip.
        let bedOpacity: Double = {
            switch aspect {
            case .rest:       return 0.05
            case .brightness: return 0.12 * brightnessFrac
            default:          return 0.12
            }
        }()

        // Faint dot bed.
        for i in 0..<Self.bedDots {
            let x = size.width * Double(i) / Double(Self.bedDots - 1)
            ctx.fill(dot(x, midY, 1.0), with: .color(Theme.comet.opacity(bedOpacity)))
        }

        let cx = size.width * 0.5
        let ax = size.width * amber
        let fx = size.width * followFrac

        // Aspect-specific annotation drawn under the reference dots.
        switch aspect {
        case .backswing:
            arrow(ctx, from: cx, to: ax, midY, Theme.comet.opacity(0.85))
        case .downswing:
            arrow(ctx, from: ax, to: cx, midY, Theme.comet.opacity(0.85))
        case .followThrough:
            arrow(ctx, from: cx, to: fx, midY, Theme.comet.opacity(0.85))
        case .release:
            gradientArrow(ctx, from: ax, to: cx, midY)
        case .topHold:
            pauseBars(ctx, at: ax, midY)
        case .getReady:
            rings(ctx, at: cx, midY)
        case .finishHold:
            holdMark(ctx, at: fx, midY)
        case .brightness:
            break   // dots below carry the brightness
        case .rails, .rest, .aimDot:
            break
        }

        // Reference dots on top.
        let dim: Double = {
            switch aspect {
            case .brightness: return max(0.18, brightnessFrac)   // stay above the dimmed bed
            case .rest:       return 0.4                          // faint but present: a dark strip, not empty
            default:          return 1.0
            }
        }()
        if showExtent {
            ctx.fill(dot(0, midY, 2.6), with: .color(Theme.red.opacity(0.85 * dim)))
            ctx.fill(dot(size.width, midY, 2.6), with: .color(Theme.red.opacity(0.85 * dim)))
        }
        if aspect != .finishHold {
            ctx.fill(dot(ax, midY, 3), with: .color(Theme.amber.opacity(dim)))
        }
        // Impact dot: brighter for getReady/rails where it is the subject.
        let impactOpacity = (aspect == .getReady || aspect == .rails) ? 1.0 : 0.9
        ctx.fill(dot(cx, midY, aspect == .getReady ? 3.4 : 3), with: .color(Theme.green.opacity(impactOpacity * dim)))

        // Purple weight-shift dot, a couple of LEDs to the follow (left) side of impact.
        if aspect == .aimDot {
            ctx.fill(dot(size.width * (flipped ? 0.56 : 0.44), midY, 3), with: .color(Theme.purple))
        }
    }

    // MARK: Primitives

    private func dot(_ x: Double, _ y: Double, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    /// A thin line from a to b with a small arrowhead at b.
    private func arrow(_ ctx: GraphicsContext, from a: Double, to b: Double, _ y: Double, _ color: Color) {
        var line = Path()
        line.move(to: CGPoint(x: a, y: y))
        line.addLine(to: CGPoint(x: b, y: y))
        ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        head(ctx, to: b, y, dir: b >= a ? 1 : -1, color)
    }

    /// Release: the downswing segment fading in toward impact (speed gathering late).
    private func gradientArrow(_ ctx: GraphicsContext, from a: Double, to b: Double, _ y: Double) {
        let steps = 12
        for k in 0..<steps {
            let t0 = Double(k) / Double(steps)
            let t1 = Double(k + 1) / Double(steps)
            var seg = Path()
            seg.move(to: CGPoint(x: a + (b - a) * t0, y: y))
            seg.addLine(to: CGPoint(x: a + (b - a) * t1, y: y))
            ctx.stroke(seg, with: .color(Theme.comet.opacity(0.15 + 0.75 * t0)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        head(ctx, to: b, y, dir: b >= a ? 1 : -1, Theme.comet.opacity(0.9))
    }

    private func head(_ ctx: GraphicsContext, to x: Double, _ y: Double, dir: Double, _ color: Color) {
        let s = 3.5
        var tri = Path()
        tri.move(to: CGPoint(x: x, y: y))
        tri.addLine(to: CGPoint(x: x - dir * s, y: y - s))
        tri.addLine(to: CGPoint(x: x - dir * s, y: y + s))
        tri.closeSubpath()
        ctx.fill(tri, with: .color(color))
    }

    private func pauseBars(_ ctx: GraphicsContext, at x: Double, _ y: Double) {
        for dx in [-2.4, 2.4] {
            let r = CGRect(x: x + dx - 0.9, y: y - 5, width: 1.8, height: 10)
            ctx.fill(Path(roundedRect: r, cornerRadius: 0.9), with: .color(Theme.amber.opacity(0.5)))
        }
    }

    private func rings(_ ctx: GraphicsContext, at x: Double, _ y: Double) {
        for (i, r) in [5.0, 8.0].enumerated() {
            ctx.stroke(dot(x, y, r), with: .color(Theme.green.opacity(0.35 - Double(i) * 0.12)), lineWidth: 1)
        }
    }

    private func holdMark(_ ctx: GraphicsContext, at x: Double, _ y: Double) {
        ctx.fill(dot(x, y, 3), with: .color(Theme.comet.opacity(0.9)))
        for dx in [-2.4, 2.4] {
            let r = CGRect(x: x + dx - 0.7, y: y - 5, width: 1.4, height: 10)
            ctx.fill(Path(roundedRect: r, cornerRadius: 0.7), with: .color(Theme.comet.opacity(0.35)))
        }
    }
}
