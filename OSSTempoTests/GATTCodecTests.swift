//
//  GATTCodecTests.swift
//  OSSTempoTests
//

import Testing
import Foundation
@testable import OSSTempo

@Suite struct GATTCodecTests {

    // MARK: Little-endian u16 encoding

    @Test func encodesKnownU16ValuesLittleEndian() {
        #expect([UInt8](GATTCodec.encodeU16LE(700)) == [0xBC, 0x02])
        #expect([UInt8](GATTCodec.encodeU16LE(5000)) == [0x88, 0x13])
        #expect([UInt8](GATTCodec.encodeU16LE(100)) == [0x64, 0x00])
        #expect([UInt8](GATTCodec.encodeU16LE(0)) == [0x00, 0x00])
    }

    @Test func encodesU8() {
        #expect([UInt8](GATTCodec.encodeU8(58)) == [58])
        #expect([UInt8](GATTCodec.encodeU8(255)) == [255])
    }

    // MARK: Short-buffer decode parity with firmware u16()

    @Test func decodeU16HandlesShortBuffers() {
        #expect(GATTCodec.decodeU16LE(Data()) == nil)
        #expect(GATTCodec.decodeU16LE(Data([0x2A])) == 0x2A)             // [b] → b
        #expect(GATTCodec.decodeU16LE(Data([0xBC, 0x02])) == 700)        // LE
        #expect(GATTCodec.decodeU16LE(Data([0xBC, 0x02, 0xFF])) == 700)  // extra bytes ignored
    }

    @Test func decodeU8HandlesEmpty() {
        #expect(GATTCodec.decodeU8(Data()) == nil)
        #expect(GATTCodec.decodeU8(Data([40])) == 40)
    }

    // MARK: Round-trip every param

    @Test(arguments: Param.allCases)
    func roundTripsWithinRange(_ param: Param) {
        let mid = (param.clampRange.lowerBound + param.clampRange.upperBound) / 2
        let decoded = GATTCodec.decode(param, GATTCodec.encode(param, mid))
        #expect(decoded == mid)
    }

    // MARK: Clamp-on-encode boundaries

    @Test func clampsReachOnEncode() {
        #expect(GATTCodec.decode(.reachLeds, GATTCodec.encode(.reachLeds, 72)) == 71)  // > HALF
        #expect(GATTCodec.decode(.reachLeds, GATTCodec.encode(.reachLeds, 0)) == 1)    // < 1
        #expect(GATTCodec.decode(.reachLeds, GATTCodec.encode(.reachLeds, 58)) == 58)
    }

    @Test func clampsBrightnessAndRelease() {
        #expect(GATTCodec.decode(.brightness, GATTCodec.encode(.brightness, 256)) == 255)
        #expect(GATTCodec.decode(.brightness, GATTCodec.encode(.brightness, -5)) == 0)
        #expect(GATTCodec.decode(.release, GATTCodec.encode(.release, 101)) == 100)
        #expect(GATTCodec.decode(.release, GATTCodec.encode(.release, -1)) == 0)
    }

    @Test func clampsU16Boundaries() {
        #expect(GATTCodec.decode(.backswingMs, GATTCodec.encode(.backswingMs, 99)) == 100)
        #expect(GATTCodec.decode(.backswingMs, GATTCodec.encode(.backswingMs, 5001)) == 5000)
        #expect(GATTCodec.decode(.restMs, GATTCodec.encode(.restMs, 20001)) == 20000)
    }

    // MARK: Swing length (…0019, uint16 LE) and shot (…001a, uint8)

    @Test func swingLengthIsTwoBytesLittleEndianClampedTo1Through300() {
        #expect(Param.swingDeg.width == .u16)
        #expect([UInt8](GATTCodec.encode(.swingDeg, 268)) == [0x0C, 0x01])
        #expect([UInt8](GATTCodec.encode(.swingDeg, 300)) == [0x2C, 0x01])
        #expect([UInt8](GATTCodec.encode(.swingDeg, 156)) == [0x9C, 0x00])
        #expect([UInt8](GATTCodec.encode(.swingDeg, 0)) == [0x01, 0x00])         // a zero plays as 1
        #expect([UInt8](GATTCodec.encode(.swingDeg, 301)) == [0x2C, 0x01])
        for v in [1, 90, 255, 256, 268, 300] {
            #expect(GATTCodec.decode(.swingDeg, GATTCodec.encode(.swingDeg, v)) == v)
        }
        #expect(GATTCodec.decode(.swingDeg, Data([0x0C, 0x01])) == 268)
        #expect(GATTCodec.decode(.swingDeg, Data([0x5A])) == 90)                 // short buffer, as firmware u16()
    }

    @Test func shotIsOneByteClampedTo0Through2() {
        #expect(Param.shot.width == .u8)
        for v in 0...2 {
            #expect([UInt8](GATTCodec.encode(.shot, v)) == [UInt8(v)])
            #expect(GATTCodec.decode(.shot, Data([UInt8(v)])) == v)
        }
        #expect([UInt8](GATTCodec.encode(.shot, 3)) == [0x02])                   // the stick reads 3...255 back as 2
        #expect([UInt8](GATTCodec.encode(.shot, -1)) == [0x00])
    }

    // MARK: Enum byte validation (out-of-range → nil, dropped)

    @Test func invalidModeAndControlBytesAreNil() {
        #expect(Mode(rawValue: 3) == nil)
        #expect(Mode(rawValue: 2) == .wedge)
        #expect(Control(rawValue: 5) == nil)
        #expect(Mode(rawValue: 0) == .putt)
        #expect(Control(rawValue: 3) == .preview)
        #expect(Control(rawValue: 4) == .off)
    }
}
