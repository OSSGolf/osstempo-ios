//
//  PuttKinematicsParityTests.swift
//  OSSTempoTests
//
//  The putt the app previews is the putt the stick plays. `putt_kinematics_golden.csv` is the
//  firmware's own output (osstempo `firmware_tests/golden_kinematics.cpp --csv`, which compiles the
//  shipped `stroke_kinematics.h`): for each case, its settings, the follow-through and cycle
//  durations in ms, and head positions in LEDs on a 16 ms grid. Durations must match exactly and
//  positions to 1e-3 LED. The two exhaustive duration checksums are the ones the firmware and the
//  web page assert, so a change to the float32 operation order anywhere shows up here.
//
//  The copy is pinned by its SHA-256. After a deliberate firmware change, copy the new file over
//  this one, update the hash, and check the copies with
//  `OSSTEMPO_REPO=/path/to/osstempo Tools/check_shared_vectors.sh`.
//

import CryptoKit
import Foundation
import Testing
@testable import OSSTempo

/// Anchors `Bundle(for:)` to the test bundle so the golden CSV resource resolves.
private final class PuttGoldenBundleAnchor {}

@Suite struct PuttKinematicsParityTests {

    private static let goldenSHA256 = "019cb4db8e884efd7eb9d02805a5d2420e806da0f6829f4f0f1bd1b35b724e0d"
    private static let positionTolerance = 1e-3      // LEDs

    private struct Case {
        let id: String
        var settings: TempoSettings
        let followDurMs: Int
        let cycleMs: Int
        var samples: [(u: Int, position: Double)] = []
    }

    private struct Golden {
        let kinematics: Int
        let cases: [Case]
    }

    private static func goldenData() throws -> Data {
        let bundle = Bundle(for: PuttGoldenBundleAnchor.self)
        let url = try #require(bundle.url(forResource: "putt_kinematics_golden", withExtension: "csv"),
                               "putt_kinematics_golden.csv must be bundled in the test target")
        return try Data(contentsOf: url)
    }

    /// `# kinematics=N`, then `C` rows (id, backswing, downswing, reach, top hold, release, follow on,
    /// through, start, get-ready, hold, followDurMs, cycleMs), each followed by its `S` rows (id, u, LED).
    private static func golden() throws -> Golden {
        let text = try #require(String(data: try goldenData(), encoding: .utf8))
        var kinematics: Int?
        var cases: [Case] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("# kinematics=") {
                kinematics = Int(line.dropFirst("# kinematics=".count))
                continue
            }
            if line.hasPrefix("#") { continue }
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            switch f.first {
            case "C":
                try #require(f.count == 14, "C row: \(line)")
                let n = try f[2...].map { try #require(Int($0), "C row field '\($0)'") }
                var s = TempoSettings()
                s.mode = .putt
                s.active = Profile(backswingMs: n[0], downswingMs: n[1], reachLeds: n[2], topHoldMs: n[3],
                                   release: n[4], followMs: n[5])
                s.global.throughMode = n[6]
                s.global.startMode = n[7]
                s.global.getReadyMs = n[8]
                s.global.holdMs = n[9]
                cases.append(Case(id: f[1], settings: s, followDurMs: n[10], cycleMs: n[11]))
            case "S":
                try #require(f.count == 4, "S row: \(line)")
                try #require(cases.last?.id == f[1], "S row \(f[1]) outside its case")
                let u = try #require(Int(f[2])), x = try #require(Double(f[3]))
                cases[cases.count - 1].samples.append((u, x))
            default:
                Issue.record("unexpected row: \(line)")
            }
        }
        return Golden(kinematics: try #require(kinematics, "the first line names the kinematics version"), cases: cases)
    }

    @Test func theCopyIsThePinnedFile() throws {
        let digest = SHA256.hash(data: try Self.goldenData()).map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.goldenSHA256)
    }

    /// The CSV's first line is the first kinematics version that played today's putt (firmware
    /// `KIN_PUTT_SINCE`), so a version bump for the swing leaves this file and its pin alone.
    @Test func itIsTheKinematicsThisAppPlays() throws {
        #expect(try Self.golden().kinematics == StrokeKinematics.puttKinematicsSince)
        #expect(StrokeKinematics.puttKinematicsSince <= StrokeKinematics.kinematicsVersion)
    }

    @Test func everyCaseHasTheSticksDurations() throws {
        let cases = try Self.golden().cases
        #expect(cases.count == 24)
        for c in cases {
            #expect(StrokeKinematics.followDurationMs(c.settings) == c.followDurMs, "\(c.id): follow-through")
            #expect(StrokeKinematics.cycleMs(c.settings) == c.cycleMs, "\(c.id): cycle")
        }
    }

    @Test func everySampleIsTheSticksPosition() throws {
        var compared = 0, worst = 0.0
        for c in try Self.golden().cases {
            #expect(c.samples.count > 50, "\(c.id) is sampled")
            for (u, want) in c.samples {
                let got = StrokeKinematics.center
                    + StrokeKinematics.position(at: Double(u) / 1000, c.settings) * StrokeKinematics.half
                worst = max(worst, abs(got - want))
                #expect(abs(got - want) <= Self.positionTolerance, "\(c.id) at \(u) ms: \(got), the stick \(want)")
                compared += 1
            }
        }
        #expect(compared > 5000)
        #expect(worst <= Self.positionTolerance)
    }

    // MARK: The exhaustive duration checksums (firmware golden_kinematics.cpp, web check_putt_kinematics.js)

    /// h = 2166136261; for each duration v, h = (h XOR v) × 16777619 mod 2^32: one step per duration.
    private struct Checksum {
        var hash: UInt32 = 2_166_136_261
        var sum: UInt64 = 0
        var count = 0
        var shortest = Int.max, longest = 0
        mutating func add(_ v: Int) {
            hash = (hash ^ UInt32(v)) &* 16_777_619
            sum += UInt64(v); count += 1
            shortest = min(shortest, v); longest = max(longest, v)
        }
    }

    /// The firmware sweep's profile: its default putt with the follow-through on.
    private func profile(downswingMs: Int, reachLeds: Int, release: Int) -> Profile {
        Profile(backswingMs: 670, downswingMs: downswingMs, reachLeds: reachLeds, topHoldMs: 0,
                release: release, followMs: 350)
    }

    @Test func tourFinishDurationsMatchTheStickEverywhere() {
        var c = Checksum()
        for reach in 1...71 {
            for down in 100...5000 {
                c.add(StrokeKinematics.followDurationMs(profile(downswingMs: down, reachLeds: reach, release: 0),
                                                        mode: .putt, throughMode: StrokeKinematics.throughTour))
            }
        }
        #expect(c.count == 347_971)
        #expect(c.hash == 0xbeea40ea)
        #expect(c.sum == 1_248_346_891)
        #expect(c.shortest == 89 && c.longest == 7950)            // Td 100 at reach 71; Td 5000 at reach 1
    }

    @Test func constantSpeedDurationsMatchTheStickEverywhere() {
        var c = Checksum()
        for release in 0...100 {
            for down in 100...5000 {
                c.add(StrokeKinematics.followDurationMs(profile(downswingMs: down, reachLeds: 23, release: release),
                                                        mode: .putt, throughMode: StrokeKinematics.throughConstant))
            }
        }
        #expect(c.count == 495_001)
        #expect(c.hash == 0x61165847)
        #expect(c.sum == 437_582_038)
    }
}
