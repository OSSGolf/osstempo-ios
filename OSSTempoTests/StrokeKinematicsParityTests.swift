//
//  StrokeKinematicsParityTests.swift
//  OSSTempoTests
//
//  Asserts the Swift easing port against the C-derived golden CSV
//  (Tools/dump_kinematics.c → golden_easing.csv), plus structural properties of
//  position(at:) — reach scaling, segment boundaries, and zero velocity at
//  turnarounds.
//

import Testing
import Foundation
@testable import OSSTempo

/// Anchors `Bundle(for:)` to the test bundle so the golden CSV resource resolves.
private final class TestBundleAnchor {}

@Suite struct StrokeKinematicsParityTests {

    private static let tolerance = 1e-5

    private static func goldenRows() throws -> [(fn: String, release: Double, phase: Double, value: Double)] {
        let bundle = Bundle(for: TestBundleAnchor.self)
        let url = try #require(bundle.url(forResource: "golden_easing", withExtension: "csv"),
                               "golden_easing.csv must be bundled in the test target")
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").dropFirst().compactMap { line in
            let f = line.split(separator: ",")
            guard f.count == 4, let rel = Double(f[1]), let ph = Double(f[2]), let v = Double(f[3]) else { return nil }
            return (String(f[0]), rel, ph, v)
        }
    }

    @Test func easingMatchesGoldenOracle() throws {
        let rows = try Self.goldenRows()
        #expect(rows.count >= 50)
        for row in rows {
            let actual: Double
            switch row.fn {
            case "easeInOut": actual = StrokeKinematics.easeInOut(row.phase)
            case "easeOut":   actual = StrokeKinematics.easeOut(row.phase)
            case "dropEase":  actual = StrokeKinematics.dropEase(row.phase, release01: row.release)
            default: Issue.record("unknown fn \(row.fn)"); continue
            }
            #expect(abs(actual - row.value) < Self.tolerance,
                    "\(row.fn)(\(row.phase), rel=\(row.release)) = \(actual), expected \(row.value)")
        }
    }

    // MARK: position(at:) structure

    /// Time (seconds) at the top of backswing = after the get-ready countdown + backswing.
    private func topOfBackswingTime(_ s: TempoSettings) -> TimeInterval {
        Double(s.global.getReadyMs) / 1000.0 + Double(s.active.backswingMs) / 1000.0
    }

    @Test func positionAtTopEqualsReachOverHalf() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let expected = Double(s.active.reachLeds) / StrokeKinematics.half
            let pos = StrokeKinematics.position(at: topOfBackswingTime(s), s)
            #expect(abs(pos - expected) < 1e-6, "mode \(mode): pos \(pos) != \(expected)")
        }
    }

    @Test func getReadyHoldsCometAtCenter() {
        let s = TempoSettings()  // get-ready countdown 1000ms → comet at center for [0, 1s)
        #expect(StrokeKinematics.position(at: 0.0, s) == 0)
        #expect(StrokeKinematics.position(at: 0.5, s) == 0)
        #expect(StrokeKinematics.position(at: 0.999, s) == 0)
        #expect(StrokeKinematics.position(at: 1.0, s) == 0)   // stroke start, also at center
    }

    @Test func impactReturnsToCenter() {
        // Putt impact = get-ready + back + down.
        let s = TempoSettings()
        let impact = 1.0 + 0.7 + 0.35
        #expect(abs(StrokeKinematics.position(at: impact, s)) < 1e-6)
    }

    @Test func zeroVelocityAtTopTurnaround() {
        for mode in Mode.allCases {
            var s = TempoSettings(); s.mode = mode
            let t = topOfBackswingTime(s)
            let dt = 1e-4
            let v = (StrokeKinematics.position(at: t + dt, s) - StrokeKinematics.position(at: t - dt, s)) / (2 * dt)
            #expect(abs(v) < 0.02, "mode \(mode): velocity at top = \(v), expected ~0")
        }
    }

    @Test func cometBoundsMatchSegments() {
        let s = TempoSettings()  // putt, getReady 1s, back 0.7
        let reachN = Double(s.active.reachLeds) / StrokeKinematics.half
        // Backswing window [getReady, getReady+back): bounded [impact, amber].
        let backMid = StrokeKinematics.cometBounds(at: 1.0 + 0.35, s)
        #expect(abs(backMid.lo - 0) < 1e-9)
        #expect(abs(backMid.hi - reachN) < 1e-9)
        // Through-stroke (after backswing): envelope [-amber, amber].
        let through = StrokeKinematics.cometBounds(at: 1.0 + 0.7 + 0.2, s)
        #expect(abs(through.lo - (-reachN)) < 1e-9)
        #expect(abs(through.hi - reachN) < 1e-9)
    }

    @Test func cycleDurationComposesAllPhases() {
        let s = TempoSettings()  // putt: 1000 + (700+350+350) + 600 + 3000 = 6000ms
        #expect(abs(StrokeKinematics.cycleDuration(s) - 6.0) < 1e-9)
    }
}
