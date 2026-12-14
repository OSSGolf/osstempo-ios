//
//  PuttDistanceVectorTests.swift
//  OSSTempoTests
//
//  The suggested backswing and the calibration the app computes are the web page's.
//  `putt_distance_vectors.json` is written by the web page's own functions (osstempo
//  `node web/check_putt_distance.js --emit`, which runs `suggest()` and `calibrate()` from
//  `web/index.html` as they stand and checks them against the plan's chain written out again):
//  `vectors` are suggestion inputs with `ideal`, `reach`, `exceedsStrip`, `steep`, `steepLimitPct`;
//  `calibration` rows are the same inputs plus `rollFt` (absent = not a number) with `result`
//  `{ cal, clamped }` or null for a rejected roll. Everything must match exactly, the doubles bit
//  for bit: `suggest` and `calibrate` are the web page's operations in the web page's order.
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
private final class PuttDistanceVectorsBundleAnchor {}

@Suite struct PuttDistanceVectorTests {

    private static let vectorsSHA256 = "2640021fdd30b5e3aec28d2600cabee101ca31e0eb39f250bf527f039e175902"
    private static let tolerance = 1e-9

    private struct File: Decodable {
        let model: Int
        let vectors: [Vector]
        let calibration: [CalibrationVector]
    }

    private struct Vector: Decodable {
        let feet: Double, downswingMs: Int, release: Int
        let stimp: Double, slopePct: Double, pastIn: Double, cal: Double
        let ideal: Double, reach: Int, exceedsStrip: Bool, steep: Bool, steepLimitPct: Double

        var green: GreenConditions { GreenConditions(stimp: stimp, slopePct: slopePct, pastIn: pastIn, cal: cal) }
    }

    private struct CalibrationVector: Decodable {
        struct Result: Decodable { let cal: Double, clamped: Bool }
        let feet: Double, downswingMs: Int, release: Int
        let stimp: Double, slopePct: Double, pastIn: Double, cal: Double
        /// Absent in the file for a roll that is not a number (JSON has none).
        let rollFt: Double?
        let result: Result?

        var green: GreenConditions { GreenConditions(stimp: stimp, slopePct: slopePct, pastIn: pastIn, cal: cal) }
    }

    private static func data() throws -> Data {
        let bundle = Bundle(for: PuttDistanceVectorsBundleAnchor.self)
        let url = try #require(bundle.url(forResource: "putt_distance_vectors", withExtension: "json"),
                               "putt_distance_vectors.json must be bundled in the test target")
        return try Data(contentsOf: url)
    }

    private static func file() throws -> File { try JSONDecoder().decode(File.self, from: try data()) }

    @Test func theCopyIsThePinnedFile() throws {
        let digest = SHA256.hash(data: try Self.data()).map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.vectorsSHA256)
    }

    @Test func itIsTheDistanceModelThisAppSuggests() throws {
        #expect(try Self.file().model == PuttDistance.modelVersion)
    }

    @Test func everySuggestionIsTheWebPages() throws {
        let vectors = try Self.file().vectors
        try #require(vectors.count > 100)
        for v in vectors {
            let s = PuttDistance.suggest(feet: v.feet, downswingMs: v.downswingMs, release: v.release, green: v.green)
            let at = "\(v.feet) ft, \(v.downswingMs) ms, release \(v.release), \(v.green)"
            #expect(s.reach == v.reach, "reach at \(at)")
            #expect(s.exceedsStrip == v.exceedsStrip, "exceedsStrip at \(at)")
            #expect(s.steep == v.steep, "steep at \(at)")
            // The same operations in the same order as the web page's suggest(), so bit for bit.
            #expect(s.ideal == v.ideal, "ideal \(s.ideal) vs \(v.ideal) at \(at)")
            #expect(s.steepLimitPct == v.steepLimitPct, "steepLimitPct at \(at)")
        }
        #expect(vectors.count == 163)
        // The file reaches both clamps and both sides of the steep limit, or the test proves less.
        #expect(vectors.contains { $0.exceedsStrip } && vectors.contains { $0.reach == 1 })
        #expect(vectors.contains { $0.steep } && vectors.contains { !$0.steep && $0.slopePct < 0 })
    }

    @Test func everyCalibrationIsTheWebPages() throws {
        let rows = try Self.file().calibration
        try #require(!rows.isEmpty)
        for v in rows {
            let got = v.rollFt.flatMap {
                PuttDistance.calibrate(feet: v.feet, downswingMs: v.downswingMs, release: v.release, green: v.green, rollFt: $0)
            }
            let at = "\(v.feet) ft, roll \(v.rollFt.map { "\($0)" } ?? "none"), \(v.green)"
            guard let want = v.result else {
                #expect(got == nil, "a rejected roll at \(at)")
                continue
            }
            let result = try #require(got, "a result at \(at)")
            #expect(result.clamped == want.clamped, "clamped at \(at)")
            #expect(result.cal == want.cal, "cal \(result.cal) vs \(want.cal) at \(at)")
            if abs(want.cal - v.cal) < Self.tolerance {          // a roll the model predicts keeps the factor
                #expect(abs(result.cal - v.cal) <= 1e-12, "identity at \(at)")
            }
        }
        #expect(rows.contains { $0.rollFt == nil && $0.result == nil })
        #expect(rows.contains { $0.result?.clamped == true } && rows.contains { $0.result?.clamped == false })
    }
}
