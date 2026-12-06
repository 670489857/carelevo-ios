import Foundation

public enum ProtocolError: Error, Equatable, CustomStringConvertible {
    case truncated(expected: Int, actual: Int)
    case unexpectedOpcode(expected: UInt8, actual: UInt8?)
    case invalidValue(String)
    case timeout
    case disconnected
    case busy
    case notConnected
    case transport(String)

    public var description: String {
        switch self {
        case let .truncated(expected, actual):
            return "frame too short: need \(expected), got \(actual)"
        case let .unexpectedOpcode(expected, actual):
            let got = actual.map { String(format: "0x%02X", $0) } ?? "empty"
            return "unexpected opcode: expected 0x\(String(format: "%02X", expected)), got \(got)"
        case let .invalidValue(message):
            return "invalid value: \(message)"
        case .timeout:
            return "operation timed out"
        case .disconnected:
            return "bluetooth disconnected"
        case .busy:
            return "another operation is in progress"
        case .notConnected:
            return "patch is not connected"
        case let .transport(message):
            return "transport error: \(message)"
        }
    }
}

public extension Array where Element == UInt8 {

    /// Unsigned byte at `index`.
    func u(_ index: Int) -> UInt8 {
        self[index]
    }

    /// Uppercase hex without separators.
    var hexString: String {
        map { String(format: "%02X", $0) }.joined()
    }

    /// ASCII string over `range` (each byte is one character).
    func ascii(_ range: ClosedRange<Int>) -> String {
        range.compactMap { index in
            guard index < count else { return nil }
            return String(UnicodeScalar(self[index]))
        }.joined()
    }

    /// The protocol concatenates each byte's *decimal* value for the model name.
    func decimalString(_ range: ClosedRange<Int>) -> String {
        range.compactMap { index in
            guard index < count else { return nil }
            return String(self[index])
        }.joined()
    }
}

/// Parses a hex string (spaces / `0x` allowed) into bytes.
public func bytesFromHex(_ string: String) throws -> [UInt8] {
    var hex = string.replacingOccurrences(of: " ", with: "")
    hex = hex.replacingOccurrences(of: "0x", with: "")
    hex = hex.uppercased()
    guard hex.count % 2 == 0 else {
        throw ProtocolError.invalidValue("odd-length hex string: \(string)")
    }
    var result: [UInt8] = []
    result.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<next], radix: 16) else {
            throw ProtocolError.invalidValue("invalid hex byte in: \(string)")
        }
        result.append(byte)
        index = next
    }
    return result
}

/// Encodes a rate/dose as `[whole, hundredths]`, HALF_UP on two decimals — the same wire
/// contract as AAPS's `encodeUnitCenti`. Decimal parsing avoids binary-float surprises.
public func encodeUnitCenti(_ value: Double) throws -> [UInt8] {
    guard value.isFinite, value >= 0 else {
        throw ProtocolError.invalidValue("rate out of range: \(value)")
    }
    let decimal = Decimal(string: String(value)) ?? Decimal(value)
    var source = decimal
    var rounded = Decimal()
    NSDecimalRound(&rounded, &source, 2, .plain)
    let number = NSDecimalNumber(decimal: rounded).doubleValue
    let whole = Int(number)
    let centi = Int(((number - Double(whole)) * 100).rounded())
    guard whole >= 0, whole <= 255, centi >= 0, centi <= 99 else {
        throw ProtocolError.invalidValue("rate does not fit two bytes: \(value)")
    }
    return [UInt8(whole), UInt8(centi)]
}

/// XOR accumulator used by the CareLevo app-auth handshake.
public func xorChecksum(_ bytes: [UInt8], key: UInt8 = 0) -> UInt8 {
    bytes.reduce(key) { $0 ^ $1 }
}
