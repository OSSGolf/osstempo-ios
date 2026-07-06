//
//  GATTCodec.swift
//  OSSTempo
//
//  Byte (de)serialization for the GATT characteristics. All multi-byte values are
//  little-endian. Decoding mirrors the firmware's defensive `u16()` lambda:
//  an empty buffer is undecodable (nil), a single byte is read as a u8, and any
//  longer buffer takes the first two bytes as the LE u16.
//

import Foundation

nonisolated enum GATTCodec {

    // MARK: Primitive encode

    static func encodeU8(_ value: Int) -> Data {
        Data([UInt8(truncatingIfNeeded: value)])
    }

    static func encodeU16LE(_ value: Int) -> Data {
        let v = UInt16(truncatingIfNeeded: value)
        return Data([UInt8(v & 0xFF), UInt8(v >> 8)])
    }

    // MARK: Primitive decode

    static func decodeU8(_ data: Data) -> Int? {
        guard let first = data.first else { return nil }
        return Int(first)
    }

    /// `[]` → nil ; `[b]` → b (firmware parity) ; `[a,b,…]` → a | b<<8.
    static func decodeU16LE(_ data: Data) -> Int? {
        let bytes = [UInt8](data)
        switch bytes.count {
        case 0:  return nil
        case 1:  return Int(bytes[0])
        default: return Int(bytes[0]) | (Int(bytes[1]) << 8)
        }
    }

    // MARK: Param-aware

    /// Clamps to the param's range, then encodes per its width.
    static func encode(_ param: Param, _ value: Int) -> Data {
        let v = value.clamped(to: param.clampRange)
        switch param.width {
        case .u8:  return encodeU8(v)
        case .u16: return encodeU16LE(v)
        }
    }

    /// Decodes per the param's width. Returns nil for an empty/undecodable buffer;
    /// the caller (transport) drops a nil rather than emitting a `.value`.
    static func decode(_ param: Param, _ data: Data) -> Int? {
        switch param.width {
        case .u8:  return decodeU8(data)
        case .u16: return decodeU16LE(data)
        }
    }
}
