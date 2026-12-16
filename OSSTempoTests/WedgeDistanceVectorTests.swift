//
//  WedgeDistanceVectorTests.swift
//  OSSTempoTests
//
//  The Wedge carry chain the app computes is the web page's (docs/swing-model.md, section 8).
//  `wedge_distance_vectors.json` is written by the web page's own functions (osstempo
//  `node web/check_wedge_distance.js --emit`, which runs `wedgeSuggest()`, `wedgeNeed()`,
//  `wedgeCarryFor()`, `wedgeAboutYd()` and `wedgeCalibrate()` from `web/index.html` and checks every
//  case against a second chain written out again): `suggestions` (vNeed, sStar, swing, release, out,
//  warn), `pastTable` (vNeed for carries past the table's last column), `carryFor` (carryYd, shownYd,
//  and aboutYd on the full-swing maximum cases) and `calibration` (carriedYd, absent = not a number,
//  with `result` `{ cal, clamped, pct }` or null for a rejected carry), plus the constants and the
//  ball-speed table. As the file's `units` says: vNeed, sStar, carryYd and cal agree to 1e-9 relative
//  (only cos, sin and atan2 may differ in the last bit between engines; the vectors keep every case
//  off a rounding, clamp or threshold edge), everything else exactly.
//
//  The copy is pinned by its SHA-256. After a deliberate change to the model, copy the new file
//  over this one, update the hash, and check the copies with
//  `OSSTEMPO_REPO=/path/to/osstempo Tools/check_shared_vectors.sh`.
//

import CryptoKit
import Foundation
import Testing
@testable import OSSTempo

/// Anchors `Bundle(for:)` to the test bundle so the vectors resource resolves.
private final class WedgeDistanceVectorsBundleAnchor {}

@Suite struct WedgeDistanceVectorTests {

    private static let vectorsSHA256 = "b37f0f4fe6f68549aec94ef08b97cb496ea8c680a89c91b911c0dc434c5f1f63"
    private static let tolerance = 1e-9

    private typealias Trajectory = WedgeDistance.Trajectory

    private struct File: Decodable {
        let model: Int
        let constants: Constants
        let table: Table
        let suggestions: [SuggestionVector]
        let pastTable: [NeedVector]
        let carryFor: [CarryVector]
        let calibration: [CalibrationVector]
    }

    private struct Constants: Decodable {
        let ydM: Double
        let deliveryKnots: [[Double]], widthKnots: [[Double]]
        let trajectoryDeg: [String: Double]
        let headKg: Double, ballKg: Double, cor: Double
        let swingBracket: [Double], carryBracketYd: [Double]
        let halvings: Int, nearFull: Double, shownMaxYd: Double
        let carryYd: [Double], loftDeg: [Double], carriedYd: [Double], cal: [Double]
    }

    private struct Table: Decodable {
        let launchDeg: [Double], carryM: [Double], ballSpeed: [[Double]]
    }

    private struct SuggestionVector: Decodable {
        let carryYd: Double, loftDeg: Double, trajectory: Trajectory, downswingMs: Int, cal: Double
        let vNeed: Double, sStar: Double, swing: Int?, release: Int?, out: Bool, warn: Bool
    }

    private struct NeedVector: Decodable {
        let carryYd: Double, loftDeg: Double, trajectory: Trajectory, cal: Double, vNeed: Double
    }

    private struct CarryVector: Decodable {
        let preset: String?
        let swing: Int, release: Int, downswingMs: Int, loftDeg: Double, trajectory: Trajectory, cal: Double
        let carryYd: Double
        /// Null in the file: "more than 160 yd".
        let shownYd: Int?
        /// Only on the full-swing maximum cases.
        let aboutYd: Int?
    }

    private struct CalibrationVector: Decodable {
        struct Result: Decodable { let cal: Double, clamped: Bool, pct: Int }
        let swing: Int, release: Int, downswingMs: Int, loftDeg: Double, trajectory: Trajectory
        /// Absent in the file for a carry that is not a number (JSON has none).
        let carriedYd: Double?
        let result: Result?
    }

    private static func data() throws -> Data {
        let bundle = Bundle(for: WedgeDistanceVectorsBundleAnchor.self)
        let url = try #require(bundle.url(forResource: "wedge_distance_vectors", withExtension: "json"),
                               "wedge_distance_vectors.json must be bundled in the test target")
        return try Data(contentsOf: url)
    }

    private static func file() throws -> File { try JSONDecoder().decode(File.self, from: try data()) }

    /// The web check's relative difference: 0 when equal, else |x − want| / |want|.
    private static func relative(_ x: Double, _ want: Double) -> Double {
        x == want ? 0 : abs(x - want) / max(abs(want), 1e-300)
    }

    private static func close(_ x: Double, _ want: Double) -> Bool { relative(x, want) <= tolerance }

    @Test func theCopyIsThePinnedFile() throws {
        let digest = SHA256.hash(data: try Self.data()).map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.vectorsSHA256)
    }

    @Test func itIsTheCarryModelThisAppSuggests() throws {
        #expect(try Self.file().model == WedgeDistance.modelVersion)
    }

    @Test func theConstantsAndTheBallSpeedTableAreTheWebPages() throws {
        let file = try Self.file()
        let c = file.constants
        let pairs = { (knots: [(x: Double, y: Double)]) in knots.map { [$0.x, $0.y] } }
        #expect(c.ydM == WedgeDistance.metresPerYard)
        #expect(c.deliveryKnots == pairs(WedgeDistance.deliveryKnots))
        #expect(c.widthKnots == pairs(WedgeDistance.widthKnots))
        #expect(c.trajectoryDeg == Dictionary(uniqueKeysWithValues: Trajectory.allCases.map { ($0.rawValue, $0.spinLoftStepDeg) }))
        #expect(c.headKg == WedgeDistance.headKg && c.ballKg == WedgeDistance.ballKg && c.cor == WedgeDistance.cor)
        #expect(c.swingBracket == [WedgeDistance.swingMinDeg, WedgeDistance.swingFullDeg])
        #expect(c.carryBracketYd == [0, WedgeDistance.carryTopYd])
        #expect(c.halvings == WedgeDistance.halvings)
        #expect(c.nearFull == WedgeDistance.nearFullShare && c.shownMaxYd == WedgeDistance.shownMaxYd)
        let bounds = { (r: ClosedRange<Double>) in [r.lowerBound, r.upperBound] }
        #expect(c.carryYd == bounds(WedgeDistance.carryRangeYd) && c.loftDeg == bounds(WedgeDistance.loftRangeDeg))
        #expect(c.carriedYd == bounds(WedgeDistance.carriedRangeYd) && c.cal == bounds(WedgeDistance.calRange))
        #expect(file.table.launchDeg == WedgeDistance.tableLaunchDeg)
        #expect(file.table.carryM == WedgeDistance.tableCarryM)
        #expect(file.table.ballSpeed == WedgeDistance.ballSpeedTable)
    }

    @Test func everySuggestionIsTheWebPages() throws {
        let vectors = try Self.file().suggestions
        try #require(vectors.count > 4000)
        for v in vectors {
            let s = WedgeDistance.suggest(carryYd: v.carryYd, loftDeg: v.loftDeg, trajectory: v.trajectory,
                                          cal: v.cal, downswingMs: v.downswingMs)
            let at = "\(v.carryYd) yd, \(v.loftDeg) deg, \(v.trajectory), \(v.downswingMs) ms, cal \(v.cal)"
            #expect(Self.close(s.vNeed, v.vNeed), "vNeed \(s.vNeed) vs \(v.vNeed) at \(at)")
            #expect(Self.close(s.sStar, v.sStar), "sStar \(s.sStar) vs \(v.sStar) at \(at)")
            #expect(s.swing == v.swing, "swing at \(at)")
            #expect(s.release == v.release, "release at \(at)")
            #expect(s.outOfReach == v.out, "out of reach at \(at)")
            #expect(s.nearFull == v.warn, "near full at \(at)")
        }
        #expect(vectors.count == 4771)
        // Out of reach writes nothing; near full never comes with out of reach.
        #expect(vectors.allSatisfy { $0.out == ($0.swing == nil) && $0.out == ($0.release == nil) && !($0.out && $0.warn) })
        // The file reaches out of reach, near full and every kind of release, or the test proves less.
        #expect(vectors.contains { $0.out } && vectors.contains { $0.warn })
        #expect(vectors.contains { $0.release == 0 } && vectors.contains { ($0.release ?? 0) > 0 && ($0.release ?? 100) < 100 })
        #expect(vectors.contains { $0.carryYd == 1 } && vectors.contains { $0.carryYd == 140 })
    }

    @Test func pastTheTableTheLastSegmentIsExtended() throws {
        let vectors = try Self.file().pastTable
        try #require(!vectors.isEmpty)
        for v in vectors {
            let n = WedgeDistance.need(carryYd: v.carryYd, loftDeg: v.loftDeg, trajectory: v.trajectory, cal: v.cal)
            #expect(Self.close(n.vNeed, v.vNeed), "vNeed \(n.vNeed) vs \(v.vNeed) at \(v.carryYd) yd, \(v.loftDeg) deg")
        }
        #expect(vectors.count == 30)
        #expect(vectors.allSatisfy { $0.carryYd > WedgeDistance.carryRangeYd.upperBound })   // past the card's carry range
    }

    @Test func everyPlayedSwingCarriesWhatTheWebPageSays() throws {
        let vectors = try Self.file().carryFor
        try #require(vectors.count > 100)
        for v in vectors {
            let r = WedgeDistance.carryFor(swing: v.swing, release: v.release, downswingMs: v.downswingMs,
                                           loftDeg: v.loftDeg, trajectory: v.trajectory, cal: v.cal)
            let at = "\(v.swing) deg, release \(v.release), \(v.downswingMs) ms, \(v.loftDeg) deg, \(v.trajectory), cal \(v.cal)"
            #expect(Self.close(r.carryYd, v.carryYd), "carryYd \(r.carryYd) vs \(v.carryYd) at \(at)")
            #expect(r.shownYd == v.shownYd, "shownYd at \(at)")
            if let about = v.aboutYd {
                #expect(WedgeDistance.aboutYd(downswingMs: v.downswingMs, loftDeg: v.loftDeg,
                                              trajectory: v.trajectory, cal: v.cal) == about, "aboutYd at \(at)")
            }
        }
        #expect(vectors.count == 262)
        // The out-of-reach figure is the full swing's carry rounded down, on more than a hundred maxima.
        let maxima = vectors.filter { $0.aboutYd != nil }
        #expect(maxima.count > 100)
        #expect(maxima.allSatisfy { $0.swing == 247 && $0.release == 100 && $0.preset == nil })
        #expect(vectors.contains { $0.shownYd == nil && $0.carryYd > WedgeDistance.shownMaxYd })
        #expect(vectors.filter { $0.preset != nil }.count == 9)
    }

    @Test func everyCalibrationIsTheWebPages() throws {
        let rows = try Self.file().calibration
        try #require(!rows.isEmpty)
        for v in rows {
            let got = v.carriedYd.flatMap {
                WedgeDistance.calibrate(swing: v.swing, release: v.release, downswingMs: v.downswingMs,
                                        loftDeg: v.loftDeg, trajectory: v.trajectory, carriedYd: $0)
            }
            let at = "\(v.swing) deg, release \(v.release), carried \(v.carriedYd.map { "\($0)" } ?? "none")"
            guard let want = v.result else {
                #expect(got == nil, "a rejected carry at \(at)")
                continue
            }
            let result = try #require(got, "a result at \(at)")
            #expect(Self.close(result.cal, want.cal), "cal \(result.cal) vs \(want.cal) at \(at)")
            #expect(result.clamped == want.clamped, "clamped at \(at)")
            #expect(result.pct == want.pct, "pct at \(at)")
        }
        #expect(rows.count == 23)
        // Both clamps, five rejected carries (one not a number) and an unchanged factor are in the file.
        #expect(rows.contains { $0.result?.clamped == true && $0.result?.cal == WedgeDistance.calRange.upperBound })
        #expect(rows.contains { $0.result?.clamped == true && $0.result?.cal == WedgeDistance.calRange.lowerBound })
        #expect(rows.filter { $0.result == nil }.count == 5 && rows.contains { $0.carriedYd == nil && $0.result == nil })
        #expect(rows.contains { $0.result?.pct == 0 })
    }
}
