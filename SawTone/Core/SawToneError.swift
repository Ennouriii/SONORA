//  SawToneError.swift
import CoreAudio
import Foundation
import os

struct SawToneError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    init(_ message: String, _ status: OSStatus) { self.message = "\(message) (\(status.fourCC))" }
    var errorDescription: String? { message }
}

extension OSStatus {
    /// Core Audio errors are often four-character codes; show them as such.
    var fourCC: String {
        let n = UInt32(bitPattern: self)
        let bytes = [24, 16, 8, 0].map { UInt8((n >> $0) & 0xff) }
        return bytes.allSatisfy { (32..<127).contains($0) } ? "'\(String(bytes: bytes, encoding: .ascii)!)'" : String(self)
    }
}

enum Log {
    static let engine = Logger(subsystem: "app.sawtone.SawTone", category: "engine")
    static let app = Logger(subsystem: "app.sawtone.SawTone", category: "app")
}
