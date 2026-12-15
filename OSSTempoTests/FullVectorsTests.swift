//
//  FullVectorsTests.swift
//  OSSTempoTests
//
//  The swing modes' reference files, written by the firmware's own host test (osstempo
//  `firmware_tests/golden_kinematics.cpp --csv`, which compiles the shipped `stroke_kinematics.h`):
//
//    full_kinematics_golden.csv   for each case, its settings, the follow-through, lead-in and cycle
//                                 durations in ms and the amber LED, then head samples (position in
//                                 LEDs, travel direction, comet level, and whether the sample sits
//                                 within float noise of a turnaround or of shaft parallel)
//    full_vectors.json            the seven exhaustive duration checksums, every preset's durations
//                                 and amber LED, the amber LED for swing lengths 0...301, the top
//                                 flash, and the validation table
//
//  The copies are pinned by their SHA-256, so a run never depends on a second checkout. After a
//  deliberate firmware change, copy the new files over these, update the hashes, and check the
//  copies with `OSSTEMPO_REPO=/path/to/osstempo Tools/check_shared_vectors.sh`. `FullVectors` reads
//  both files for the tests that hold the app to them (StrokeKinematicsParityTests,
//  FullSwingKinematicsTests).
//

import CryptoKit
import Foundation
import Testing
@testable import OSSTempo

/// Anchors `Bundle(for:)` to the test bundle so the shared files resolve.
private final class FullVectorsBundleAnchor {}

/// The two shared files, parsed as the tests read them.
enum FullVectors {

    static let goldenSHA256 = "2bfe715f3447d244651d3b132fab68a96c4ed4aeea311fe8f50d760160a1f415"
    static let vectorsSHA256 = "50526cd96572829ccfb6889251a2175db7a28c5753b26230b60ca3868235befb"

    /// The CSV's two column lines, verbatim: a change of layout fails here rather than as a misread.
    static let caseColumns = "# C,id,mode,backswingMs,downswingMs,swingDeg,topHoldMs,release,followMs,through,start,getReadyMs,holdMs,followDurMs,leadInMs,cycleMs,amberLed"
    static let sampleColumns = "# S,id,u,position,dir,level,near"

    // MARK: full_kinematics_golden.csv

    struct Sample {
        let u: Int                // ms from the cycle start
        let position: Double      // LED index, the double reference
        let dir: Int              // strokeDirAt: +1 toward LED 143, -1 toward LED 0, 0 still
        let level: Int            // cometLevelAt with the file's dim (`Vectors.levelDim`)
        let near: Bool            // within float noise of a turnaround or of shaft parallel (the web check exempts dir and level there)
    }

    struct Case {
        let id: String
        let mode: Int             // the wire value: 1 full swing, 2 wedge
        let backswingMs, downswingMs, swingDeg, topHoldMs, release, followMs: Int
        let through, start, getReadyMs, holdMs: Int
        let followDurMs, leadInMs, cycleMs, amberLed: Int
        var samples: [Sample] = []
    }

    struct Golden {
        let kinematics: Int
        let header: [String]      // every comment line, in order
        let cases: [Case]
    }

    static func data(_ name: String, _ ext: String) throws -> Data {
        let bundle = Bundle(for: FullVectorsBundleAnchor.self)
        let url = try #require(bundle.url(forResource: name, withExtension: ext),
                               "\(name).\(ext) must be bundled in the test target")
        return try Data(contentsOf: url)
    }

    static func goldenData() throws -> Data { try data("full_kinematics_golden", "csv") }
    static func vectorsData() throws -> Data { try data("full_vectors", "json") }

    /// The parsed CSV, read once for every test that needs it (72,060 rows).
    static func golden() throws -> Golden { try parsedGolden.get() }
    private static let parsedGolden = Result { try parseGolden() }

    /// `# kinematics=N` and the column comments, then `C` rows each followed by its `S` rows.
    private static func parseGolden() throws -> Golden {
        let text = try #require(String(data: try goldenData(), encoding: .utf8))
        var kinematics: Int?
        var header: [String] = []
        var cases: [Case] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("#") {
                if line.hasPrefix("# kinematics=") { kinematics = Int(line.dropFirst("# kinematics=".count)) }
                header.append(String(line))
                continue
            }
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            switch f.first {
            case "C":
                try #require(f.count == 17, "C row: \(line)")
                let n = try f[2...].map { try #require(Int($0), "C row field '\($0)'") }
                cases.append(Case(id: f[1], mode: n[0], backswingMs: n[1], downswingMs: n[2], swingDeg: n[3],
                                  topHoldMs: n[4], release: n[5], followMs: n[6], through: n[7], start: n[8],
                                  getReadyMs: n[9], holdMs: n[10], followDurMs: n[11], leadInMs: n[12],
                                  cycleMs: n[13], amberLed: n[14]))
            case "S":
                try #require(f.count == 7, "S row: \(line)")
                try #require(cases.last?.id == f[1], "S row \(f[1]) outside its case")
                let u = try #require(Int(f[2])), x = try #require(Double(f[3]))
                let dir = try #require(Int(f[4])), level = try #require(Int(f[5])), near = try #require(Int(f[6]))
                cases[cases.count - 1].samples.append(Sample(u: u, position: x, dir: dir, level: level, near: near == 1))
            default:
                Issue.record("unexpected row: \(line)")
            }
        }
        return Golden(kinematics: try #require(kinematics, "the first line names the kinematics version"),
                      header: header, cases: cases)
    }

    // MARK: full_vectors.json

    struct Preset: Decodable {
        let mode: Int
        let id: String
        let backswingMs, downswingMs, swingDeg, release, topHoldMs: Int
        let followDurMeasured, followDurConstant, rollLegMs, amberLed: Int
    }

    struct Vectors: Decodable {
        let kinematics: Int
        let positionTol: Double
        let levelDim: Int
        let checksums: [String: String]   // name → "0x…", the firmware's KIN_CHECKSUM_FULL_* / _WEDGE_*
        let presets: [Preset]
        let amberLed: [Int]               // index = swingDeg 0...301 (0 and 301 show the clamp)
        let topFlash: [[Int]]             // [u, flashMs, lit 0/1], on the default full swing

        /// A checksum as a number.
        func checksum(_ name: String) throws -> UInt32 {
            let text = try #require(checksums[name], "no checksum \(name)")
            return try #require(UInt32(text.dropFirst(2), radix: 16), "checksum \(name) = \(text)")
        }
    }

    /// The parsed JSON, read once.
    static func vectors() throws -> Vectors { try parsedVectors.get() }
    private static let parsedVectors = Result { try JSONDecoder().decode(Vectors.self, from: try vectorsData()) }
}

@Suite struct FullVectorsTests {

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test func theGoldenCopyIsThePinnedFile() throws {
        #expect(Self.sha256(try FullVectors.goldenData()) == FullVectors.goldenSHA256)
    }

    @Test func theVectorsCopyIsThePinnedFile() throws {
        #expect(Self.sha256(try FullVectors.vectorsData()) == FullVectors.vectorsSHA256)
    }

    /// The CSV's first line is the first kinematics version that played today's swing (firmware
    /// `KIN_FULL_SINCE`), which is also the Wedge shot's.
    @Test func theGoldenIsTheSwingThisAppPlays() throws {
        let kinematics = try FullVectors.golden().kinematics
        #expect(kinematics == StrokeKinematics.fullKinematicsSince)
        #expect(kinematics == StrokeKinematics.wedgeKinematicsSince)
    }

    /// The layout the readers above expect, so a misread fails here and not as a parity failure.
    @Test func theGoldenHoldsWhatTheParityTestsRead() throws {
        let golden = try FullVectors.golden()
        #expect(golden.header.count >= 3)
        #expect(golden.header.dropFirst().first == FullVectors.caseColumns)
        #expect(golden.header.dropFirst(2).first == FullVectors.sampleColumns)
        #expect(golden.cases.count == 67)
        #expect(golden.cases.filter { $0.mode == 1 }.count == 51)
        #expect(golden.cases.filter { $0.mode == 2 }.count == 16)
        #expect(Set(golden.cases.map(\.id)).count == golden.cases.count, "case ids are unique")
        for c in golden.cases {
            #expect(c.samples.count > 50, "\(c.id) is sampled")
            #expect(zip(c.samples, c.samples.dropFirst()).allSatisfy { $0.u < $1.u }, "\(c.id) in time order")
        }
        #expect(golden.cases.reduce(0) { $0 + $1.samples.count } == 72_060)
    }

    @Test func theVectorsHoldWhatTheSwingTestsRead() throws {
        let v = try FullVectors.vectors()
        #expect(v.positionTol == 1e-3)
        #expect(v.levelDim == 96)
        #expect(Set(v.checksums.keys) == ["FULL_FOLLOW", "FULL_RELEASE", "FULL_CONSTANT", "FULL_ROLL",
                                          "FULL_CROSS_MEASURED", "FULL_CROSS_CONSTANT", "WEDGE_FOLLOW"])
        for name in v.checksums.keys { _ = try v.checksum(name) }
        #expect(v.amberLed.count == 302)
        #expect(v.presets.count == 27)
        #expect(v.presets.filter { $0.mode == 1 }.count == 18)
        #expect(v.topFlash.count == 12 && v.topFlash.allSatisfy { $0.count == 3 })
    }
}
