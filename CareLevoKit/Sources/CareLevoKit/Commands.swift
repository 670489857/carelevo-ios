import Foundation

// MARK: - Command descriptors

/// A request answered by exactly one notification.
public struct Command<Response> {
    public let requestOpcode: UInt8
    public let expectedOpcode: UInt8
    public let payload: [UInt8]
    public let decoder: ([UInt8]) throws -> Response

    public init(
        requestOpcode: UInt8,
        expectedOpcode: UInt8,
        payload: [UInt8],
        decoder: @escaping ([UInt8]) throws -> Response
    ) {
        self.requestOpcode = requestOpcode
        self.expectedOpcode = expectedOpcode
        self.payload = payload
        self.decoder = decoder
    }

    public func encode() -> [UInt8] { payload }
}

/// A request answered by several notifications (e.g. patch info: 0x93 + 0x94).
public struct MultiCommand<Response> {
    public let requestOpcode: UInt8
    public let expectedOpcodes: Set<UInt8>
    public let payload: [UInt8]
    public let decoder: ([UInt8: [UInt8]]) throws -> Response

    public init(
        requestOpcode: UInt8,
        expectedOpcodes: Set<UInt8>,
        payload: [UInt8],
        decoder: @escaping ([UInt8: [UInt8]]) throws -> Response
    ) {
        self.requestOpcode = requestOpcode
        self.expectedOpcodes = expectedOpcodes
        self.payload = payload
        self.decoder = decoder
    }

    public func encode() -> [UInt8] { payload }
}

/// A request answered by a stream of notifications, terminated by a distinguished frame.
public struct StreamCommand<Response> {
    public let requestOpcode: UInt8
    public let expectedOpcode: UInt8
    public let payload: [UInt8]
    public let decoder: ([UInt8]) throws -> Response
    public let isTerminal: (Response) -> Bool

    public init(
        requestOpcode: UInt8,
        expectedOpcode: UInt8,
        payload: [UInt8],
        decoder: @escaping ([UInt8]) throws -> Response,
        isTerminal: @escaping (Response) -> Bool
    ) {
        self.requestOpcode = requestOpcode
        self.expectedOpcode = expectedOpcode
        self.payload = payload
        self.decoder = decoder
        self.isTerminal = isTerminal
    }

    public func encode() -> [UInt8] { payload }
}

// MARK: - Response models

public struct MacAddressResponse: Equatable {
    public let macAddress: String   // uppercase, no separators
    public let checkSum: String     // uppercase, no separators

    public var colonAddress: String {
        stride(from: 0, to: macAddress.count, by: 2).map { offset in
            let start = macAddress.index(macAddress.startIndex, offsetBy: offset)
            let end = macAddress.index(start, offsetBy: 2, limitedBy: macAddress.endIndex) ?? macAddress.endIndex
            return String(macAddress[start..<end]).lowercased()
        }.joined(separator: ":")
    }
}

public struct SimpleResultResponse: Equatable {
    public let resultCode: UInt8
    public var isSuccess: Bool { resultCode == 0 }
}

public struct PatchInfoResponse: Equatable {
    public let serialResultCode: UInt8
    public let serialNumber: String
    public let detailResultCode: UInt8
    public let firmwareVersion: String
    public let modelName: String
    public var isValid: Bool {
        serialResultCode == 0 && detailResultCode == 0 && !serialNumber.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

public struct SafetyCheckResponse: Equatable {
    public let resultCode: UInt8
    public let insulinVolume: Int
    public let durationSeconds: Int

    public var isProgress: Bool { resultCode == 4 || resultCode == 18 }
    public var isSuccess: Bool { resultCode == 0 }
}

public struct InfusionInfoResponse: Equatable {
    public let subId: UInt8
    public let runningMinutes: Int
    public let insulinRemaining: Double
    public let infusedTotalBasal: Double
    public let infusedTotalBolus: Double
    public let pumpStateRaw: UInt8
    public let modeRaw: UInt8
    public let realInfusedTimeSeconds: Int

    /// A stopped patch reports state 0; delivering reports other values.
    public var isDelivering: Bool { pumpStateRaw != 0 }
}

public struct AlarmFlags: Equatable {
    public let outOfInsulin: Bool
    public let operatingLifeExpired: Bool
    public let lowBattery: Bool
    public let outOfRangeTemperature: Bool
    public let autoOff: Bool
    public let unconnectedBLE: Bool
    public let patchAppIncomplete: Bool
    public let startInsulin: Bool
    public let selfDiagnosisFailed: Bool
    public let patchExpired: Bool
    public let patchError: Bool
    public let occlusionDetected: Bool
    public let userForcedTermination: Bool

    public var activeTitles: [String] {
        var titles: [String] = []
        if outOfInsulin { titles.append("胰岛素耗尽") }
        if operatingLifeExpired { titles.append("使用期限已到") }
        if lowBattery { titles.append("电量低") }
        if outOfRangeTemperature { titles.append("温度超出范围") }
        if autoOff { titles.append("自动停止") }
        if unconnectedBLE { titles.append("蓝牙未连接") }
        if patchAppIncomplete { titles.append("激活未完成") }
        if startInsulin { titles.append("请恢复输注") }
        if selfDiagnosisFailed { titles.append("自检失败") }
        if patchExpired { titles.append("贴片已过期") }
        if patchError { titles.append("贴片故障") }
        if occlusionDetected { titles.append("堵管") }
        if userForcedTermination { titles.append("已强制终止") }
        return titles
    }
}

public enum AlarmTier: UInt8, CaseIterable {
    case critical = 0xA4
    case advisory = 0xA5
    case notification = 0xA6

    /// Slots this tier actually populates. Other bytes are `unused` and must not raise alarms.
    var supportedIndexes: Set<Int> {
        switch self {
        case .critical:
            return [2, 4, 6, 7, 8, 10, 11, 12, 13, 14]
        case .advisory:
            return [2, 3, 4, 5, 6, 7, 8, 9, 11]
        case .notification:
            return [3]
        }
    }
}

public struct AlarmSnapshotResponse: Equatable {
    public let tier: AlarmTier
    public let infusing: Bool
    public let flags: AlarmFlags

    /// One entry per active slot, carrying the cause code the clear command expects.
    public var activeEntries: [ActiveAlarmEntry] {
        var entries: [ActiveAlarmEntry] = []
        func add(_ active: Bool, _ index: Int, _ cause: UInt8, _ key: String) {
            if active {
                entries.append(ActiveAlarmEntry(index: index, causeCode: cause, tier: tier, key: key))
            }
        }
        add(flags.outOfInsulin, 2, 0x01, "outOfInsulin")
        add(flags.operatingLifeExpired, 3, 0x02, "operatingLifeExpired")
        add(flags.lowBattery, 4, 0x03, "lowBattery")
        add(flags.outOfRangeTemperature, 5, 0x04, "outOfRangeTemperature")
        add(flags.autoOff, 6, 0x05, "autoOff")
        add(flags.unconnectedBLE, 7, 0x06, "unconnectedBLE")
        add(flags.patchAppIncomplete, 8, 0x07, "patchAppIncomplete")
        add(flags.startInsulin, 9, 0x08, "startInsulin")
        add(flags.selfDiagnosisFailed, 10, 0x09, "selfDiagnosisFailed")
        add(flags.patchExpired, 11, 0x0A, "patchExpired")
        add(flags.patchError, 12, 0x0B, "patchError")
        add(flags.occlusionDetected, 13, 0x0C, "occlusionDetected")
        add(flags.userForcedTermination, 14, 0x00, "userForcedTermination")
        return entries
    }
}

public struct ActiveAlarmEntry: Equatable, Identifiable {
    public let index: Int
    public let causeCode: UInt8
    public let tier: AlarmTier
    public let key: String

    public var id: String { "\(tier.rawValue)-\(index)" }

    /// Only ALERT (critical) and NOTICE (notification) alarms are clearable on the wire;
    /// WARNING (advisory) clears itself when the condition goes away.
    public var isClearable: Bool {
        tier == .critical || tier == .notification
    }

    /// The 0x47 alarm-type byte: 0xA2 for ALERT, 0xA3 for NOTICE.
    public var clearTypeByte: UInt8 {
        tier == .critical ? 0xA2 : 0xA3
    }
}

public struct AlarmClearResponse: Equatable {
    public let subId: UInt8
    public let cause: UInt8
    public let resultCode: UInt8
}

public struct PumpResumeResponse: Equatable {
    public let resultCode: UInt8
    public let mode: UInt8
    public let subId: UInt8
}

public struct ImmediateBolusResponse: Equatable {
    public let actionId: UInt8
    public let resultCode: UInt8
    public let expectedCompletionSeconds: Int
    public let remainingReservoirUnits: Double
}

public struct BolusCancelResponse: Equatable {
    public let resultCode: UInt8
    public let infusedAmount: Double
}

public struct ExtendedBolusResponse: Equatable {
    public let resultCode: UInt8
    public let expectedTimeSeconds: Int
}

public struct InfusionThresholdResponse: Equatable {
    public let type: UInt8
    public let resultCode: UInt8
}

public struct NoticeThresholdResponse: Equatable {
    public let thresholdType: UInt8
    public var isSuccess: Bool { true } // arrival of 0x75 is the success signal
}

// MARK: - Commands

public enum CareLevo {

    public static let serviceUUID = "E1B40001-FFC4-4DAA-A49B-1C92F99072AB"
    public static let notifyCharacteristicUUID = "E1B40003-FFC4-4DAA-A49B-1C92F99072AB"
    public static let writeCharacteristicUUID = "E1B40002-FFC4-4DAA-A49B-1C92F99072AB"
    public static let cccdUUID = "00002902-0000-1000-8000-00805F9B34FB"

    // MARK: Pairing

    /// 0x3B → 0x9B. Reads the patch MAC; the response checksum is derived from the MAC + this key.
    public static func macAddress(key: UInt8) -> Command<MacAddressResponse> {
        Command(
            requestOpcode: 0x3B,
            expectedOpcode: 0x9B,
            payload: [0x3B, key]
        ) { payload in
            guard payload.count >= 8 else {
                throw ProtocolError.truncated(expected: 8, actual: payload.count)
            }
            guard payload[0] == 0x9B else {
                throw ProtocolError.unexpectedOpcode(expected: 0x9B, actual: payload[0])
            }
            let mac = Array(payload[1...6]).hexString
            let checksum = Array(payload[7...]).hexString
            return MacAddressResponse(macAddress: mac, checkSum: checksum)
        }
    }

    /// 0x4B → 0xBB. App-auth with the XOR checksum byte.
    public static func appAuth(key: UInt8) -> Command<SimpleResultResponse> {
        Command(
            requestOpcode: 0x4B,
            expectedOpcode: 0xBB,
            payload: [0x4B, key]
        ) { payload in
            guard payload.count >= 2 else {
                throw ProtocolError.truncated(expected: 2, actual: payload.count)
            }
            guard payload[0] == 0xBB else {
                throw ProtocolError.unexpectedOpcode(expected: 0xBB, actual: payload[0])
            }
            return SimpleResultResponse(resultCode: payload[1])
        }
    }

    /// 0x48 → 0xA8. Alert/alarm mode; AAPS sends 0 during pairing.
    public static func alertAlarmSet(mode: UInt8) -> Command<SimpleResultResponse> {
        simple(request: 0x48, response: 0xA8, body: [0x48, mode])
    }

    /// 0x1B → 0x7B. Sets all activation thresholds at once.
    public static func thresholdSetup(
        insulinRemains: Int,
        expiryHours: Int,
        maxBasal: Double,
        maxBolus: Double,
        buzzer: Bool
    ) throws -> Command<SimpleResultResponse> {
        guard (10...255).contains(insulinRemains) else {
            throw ProtocolError.invalidValue("insulinRemains out of 10...255")
        }
        guard (24...167).contains(expiryHours) else {
            throw ProtocolError.invalidValue("expiryHours out of 24...167")
        }
        guard (0.05...15.0).contains(maxBasal) else {
            throw ProtocolError.invalidValue("maxBasal out of 0.05...15")
        }
        guard (0.05...25.0).contains(maxBolus) else {
            throw ProtocolError.invalidValue("maxBolus out of 0.05...25")
        }
        var body: [UInt8] = [0x1B, UInt8(insulinRemains), UInt8(expiryHours)]
        body += try encodeUnitCenti(maxBasal)
        body += try encodeUnitCenti(maxBolus)
        body.append(buzzer ? 0x01 : 0x00)
        return simple(request: 0x1B, response: 0x7B, body: body)
    }

    // MARK: Time & info

    static func setTimeBody(
        subId: UInt8,
        volume: Int,
        aidMode: UInt8,
        date: Date,
        timeZone: TimeZone = .current
    ) throws -> [UInt8] {
        guard (0...300).contains(volume) else {
            throw ProtocolError.invalidValue("volume out of 0...300")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let hour = parts.hour, let minute = parts.minute, let second = parts.second else {
            throw ProtocolError.invalidValue("cannot decompose date")
        }
        return [
            0x11, subId,
            UInt8(year % 100), UInt8(month), UInt8(day),
            UInt8(hour), UInt8(minute), UInt8(second),
            UInt8(volume / 100), UInt8(volume % 100),
            aidMode
        ]
    }

    /// 0x11 → 0x71. Normal clock write (subId = 1 for a timezone update).
    public static func setTime(
        subId: UInt8,
        volume: Int,
        aidMode: UInt8 = 0,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> Command<SimpleResultResponse> {
        simple(
            request: 0x11,
            response: 0x71,
            body: try setTimeBody(subId: subId, volume: volume, aidMode: aidMode, date: date, timeZone: timeZone)
        )
    }

    /// 0x11 (subId = 0) → 0x93 + 0x94. Activation variant: the patch answers with its info reports.
    public static func setTimeForPatchInfo(
        volume: Int,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> MultiCommand<PatchInfoResponse> {
        MultiCommand(
            requestOpcode: 0x11,
            expectedOpcodes: [0x93, 0x94],
            payload: try setTimeBody(subId: 0, volume: volume, aidMode: 0, date: date, timeZone: timeZone),
            decoder: decodePatchInfo
        )
    }

    /// 0x33 → 0x93 + 0x94. Explicit patch-info read.
    public static func patchInfo() -> MultiCommand<PatchInfoResponse> {
        MultiCommand(
            requestOpcode: 0x33,
            expectedOpcodes: [0x93, 0x94],
            payload: [0x33],
            decoder: decodePatchInfo
        )
    }

    /// 0x31 → 0x91. Reservoir, running time and delivered totals.
    public static func infusionInfo(inquiryType: UInt8 = 0) -> Command<InfusionInfoResponse> {
        Command(
            requestOpcode: 0x31,
            expectedOpcode: 0x91,
            payload: [0x31, inquiryType]
        ) { payload in
            guard payload.count >= 20 else {
                throw ProtocolError.truncated(expected: 20, actual: payload.count)
            }
            guard payload[0] == 0x91 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x91, actual: payload[0])
            }
            func u(_ i: Int) -> Int { Int(payload[i]) }
            return InfusionInfoResponse(
                subId: payload[1],
                runningMinutes: u(2) * 60 + u(3),
                insulinRemaining: Double(u(4) * 100 + u(5)) + Double(u(6)) / 100.0,
                infusedTotalBasal: Double(u(7)) + Double(u(8)) / 100.0,
                infusedTotalBolus: Double(u(9)) + Double(u(10)) / 100.0,
                pumpStateRaw: payload[11],
                modeRaw: payload[12],
                realInfusedTimeSeconds: (u(17) * 60 + u(18)) * 60 + u(19)
            )
        }
    }

    // MARK: Activation

    /// 0x12 → streamed 0x72 frames. The patch primes and reports progress until SUCCESS or an error.
    public static func safetyCheck() -> StreamCommand<SafetyCheckResponse> {
        StreamCommand(
            requestOpcode: 0x12,
            expectedOpcode: 0x72,
            payload: [0x12]
        ) { payload in
            guard payload.count >= 4 else {
                throw ProtocolError.truncated(expected: 4, actual: payload.count)
            }
            guard payload[0] == 0x72 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x72, actual: payload[0])
            }
            func u(_ i: Int) -> Int { Int(payload[i]) }
            let duration: Int
            if payload.count > 4 {
                duration = u(4) * 60 + u(5)
            } else {
                duration = 210
            }
            return SafetyCheckResponse(
                resultCode: payload[1],
                insulinVolume: u(2) * 100 + u(3),
                durationSeconds: duration
            )
        } isTerminal: { response in
            !response.isProgress
        }
    }

    /// 0x1A → 0x79. Cannula-insertion status; the patch may take a long time to answer.
    public static func needleStatus() -> Command<SimpleResultResponse> {
        simple(request: 0x1A, response: 0x79, body: [0x1A, 0x00])
    }

    /// 0x19 → 0x7A. Confirms the insertion result back to the patch.
    public static func needleAck(success: Bool) -> Command<SimpleResultResponse> {
        simple(request: 0x19, response: 0x7A, body: [0x19, success ? 0x00 : 0x01])
    }

    /// 0x36 → 0x96. Stops delivery and deactivates the patch.
    public static func discardPatch() -> Command<SimpleResultResponse> {
        simple(request: 0x36, response: 0x96, body: [0x36])
    }

    // MARK: Basal & bolus plumbing

    /// 0x13 → 0x73 (initial program) or 0x21 → 0x81 (update).
    /// A full program is three sequential writes with seqNo 0, 1, 2, eight hourly rates each.
    public static func basalProgram(
        update: Bool,
        seqNo: UInt8,
        speeds: [Double]
    ) throws -> Command<SimpleResultResponse> {
        guard (0...2).contains(seqNo) else {
            throw ProtocolError.invalidValue("seqNo out of 0...2")
        }
        guard !speeds.isEmpty else {
            throw ProtocolError.invalidValue("empty basal segment list")
        }
        var body: [UInt8] = [update ? 0x21 : 0x13, seqNo]
        for speed in speeds {
            body += try encodeUnitCenti(speed)
        }
        return simple(request: update ? 0x21 : 0x13, response: update ? 0x81 : 0x73, body: body)
    }

    /// 0x26 → 0x86. Suspends delivery for `durationMinutes` (max 5 h 59 min).
    public static func pumpStop(durationMinutes: Int, subId: UInt8 = 0) throws -> Command<SimpleResultResponse> {
        guard (0...359).contains(durationMinutes) else {
            throw ProtocolError.invalidValue("durationMinutes out of 0...359")
        }
        let hours = durationMinutes / 60
        let minutes = durationMinutes % 60
        return simple(
            request: 0x26,
            response: 0x86,
            body: [0x26, UInt8(hours), UInt8(minutes), subId]
        )
    }

    /// 0x27 → 0x87. Resumes a suspended patch.
    public static func pumpResume(mode: UInt8 = 1, subId: UInt8 = 0) throws -> Command<PumpResumeResponse> {
        guard (1...4).contains(mode) else {
            throw ProtocolError.invalidValue("resume mode out of 1...4")
        }
        guard [0, 1, 4].contains(subId) else {
            throw ProtocolError.invalidValue("resume subId must be 0, 1 or 4")
        }
        return Command(
            requestOpcode: 0x27,
            expectedOpcode: 0x87,
            payload: [0x27, mode, subId == 4 ? 0x04 : (subId == 1 ? 0x01 : 0x00)]
        ) { payload in
            guard payload.count >= 3 else {
                throw ProtocolError.truncated(expected: 3, actual: payload.count)
            }
            guard payload[0] == 0x87 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x87, actual: payload[0])
            }
            return PumpResumeResponse(
                resultCode: payload[1],
                mode: payload[2],
                subId: payload.count > 3 ? payload[3] : 0
            )
        }
    }

    /// 0x18 → 0x78. Buzzer reminder on/off.
    public static func buzzer(use: Bool) -> Command<SimpleResultResponse> {
        simple(request: 0x18, response: 0x78, body: [0x18, use ? 0x01 : 0x00])
    }

    // MARK: Bolus

    /// 0x24 → 0x84. Immediate bolus; the pump echoes `actionId` so a stale answer is rejected.
    public static func immediateBolus(actionId: UInt8, volume: Double) throws -> Command<ImmediateBolusResponse> {
        guard actionId > 0 else {
            throw ProtocolError.invalidValue("actionId must be 1...255")
        }
        guard volume > 0, volume <= 25.0 else {
            throw ProtocolError.invalidValue("bolus volume out of 0...25 U")
        }
        let encoded = try encodeUnitCenti(volume)
        return Command(
            requestOpcode: 0x24,
            expectedOpcode: 0x84,
            payload: [0x24, actionId, encoded[0], encoded[1]]
        ) { payload in
            guard payload.count >= 8 else {
                throw ProtocolError.truncated(expected: 8, actual: payload.count)
            }
            guard payload[0] == 0x84 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x84, actual: payload[0])
            }
            guard payload[1] == actionId else {
                throw ProtocolError.invalidValue("bolus response actionId \(payload[1]) != \(actionId)")
            }
            func u(_ i: Int) -> Int { Int(payload[i]) }
            return ImmediateBolusResponse(
                actionId: payload[1],
                resultCode: payload[2],
                expectedCompletionSeconds: u(3) * 60 + u(4),
                remainingReservoirUnits: Double(u(5) * 100 + u(6)) + Double(u(7)) / 100.0
            )
        }
    }

    /// 0x2C → 0x8C. Cancels a running immediate bolus.
    public static func cancelBolus() -> Command<BolusCancelResponse> {
        Command(
            requestOpcode: 0x2C,
            expectedOpcode: 0x8C,
            payload: [0x2C]
        ) { payload in
            guard payload.count >= 4 else {
                throw ProtocolError.truncated(expected: 4, actual: payload.count)
            }
            guard payload[0] == 0x8C else {
                throw ProtocolError.unexpectedOpcode(expected: 0x8C, actual: payload[0])
            }
            return BolusCancelResponse(
                resultCode: payload[1],
                infusedAmount: Double(payload[2]) + Double(payload[3]) / 100.0
            )
        }
    }

    /// 0x25 → 0x85. Dual-wave bolus: immediate dose plus an extended portion delivered at
    /// `extendedRate` (U/h) over the given duration.
    public static func extendedBolus(
        immediateDose: Double,
        extendedRate: Double,
        durationMinutes: Int
    ) throws -> Command<ExtendedBolusResponse> {
        guard (0...25.0).contains(immediateDose), immediateDose > 0 else {
            throw ProtocolError.invalidValue("immediate dose out of 0...25 U")
        }
        guard (0.01...15.0).contains(extendedRate) else {
            throw ProtocolError.invalidValue("extended rate out of 0.01...15 U/h")
        }
        guard (1...1440).contains(durationMinutes) else {
            throw ProtocolError.invalidValue("extended duration out of 1...1440 min")
        }
        let immediate = try encodeUnitCenti(immediateDose)
        let rate = try encodeUnitCenti(extendedRate)
        let hours = durationMinutes / 60
        let minutes = durationMinutes % 60
        return Command(
            requestOpcode: 0x25,
            expectedOpcode: 0x85,
            payload: [0x25, immediate[0], immediate[1], rate[0], rate[1], UInt8(hours), UInt8(minutes)]
        ) { payload in
            guard payload.count >= 4 else {
                throw ProtocolError.truncated(expected: 4, actual: payload.count)
            }
            guard payload[0] == 0x85 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x85, actual: payload[0])
            }
            return ExtendedBolusResponse(
                resultCode: payload[1],
                expectedTimeSeconds: Int(payload[2]) * 60 + Int(payload[3])
            )
        }
    }

    /// 0x29 → 0x89. Cancels the running extended portion.
    public static func cancelExtendedBolus() -> Command<BolusCancelResponse> {
        Command(
            requestOpcode: 0x29,
            expectedOpcode: 0x89,
            payload: [0x29]
        ) { payload in
            guard payload.count >= 4 else {
                throw ProtocolError.truncated(expected: 4, actual: payload.count)
            }
            guard payload[0] == 0x89 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x89, actual: payload[0])
            }
            return BolusCancelResponse(
                resultCode: payload[1],
                infusedAmount: Double(payload[2]) + Double(payload[3]) / 100.0
            )
        }
    }

    // MARK: Temp basal

    /// 0x23 → 0x83. Absolute temp basal; the byte-unit variant carries a trailing 0x00.
    public static func tempBasal(rate: Double, durationMinutes: Int) throws -> Command<SimpleResultResponse> {
        guard (0.05...15.0).contains(rate) else {
            throw ProtocolError.invalidValue("temp basal rate out of 0.05...15 U/h")
        }
        guard (0...1440).contains(durationMinutes) else {
            throw ProtocolError.invalidValue("temp basal duration out of 0...1440 min")
        }
        let encoded = try encodeUnitCenti(rate)
        let hours = durationMinutes / 60
        let minutes = durationMinutes % 60
        return simple(
            request: 0x23,
            response: 0x83,
            body: [0x23, encoded[0], encoded[1], UInt8(hours), UInt8(minutes), 0x00]
        )
    }

    /// 0x23 → 0x83, percent variant: five bytes, no trailing 0x00.
    public static func tempBasalPercent(percent: Double, durationMinutes: Int) throws -> Command<SimpleResultResponse> {
        guard (0...200).contains(percent) else {
            throw ProtocolError.invalidValue("temp basal percent out of 0...200")
        }
        guard (0...1440).contains(durationMinutes) else {
            throw ProtocolError.invalidValue("temp basal duration out of 0...1440 min")
        }
        let value = percent / 100.0
        let encoded = try encodeUnitCenti(value)
        let hours = durationMinutes / 60
        let minutes = durationMinutes % 60
        return simple(
            request: 0x23,
            response: 0x83,
            body: [0x23, encoded[0], encoded[1], UInt8(hours), UInt8(minutes)]
        )
    }

    /// 0x2D → 0x8D. Cancels the running temp basal.
    public static func cancelTempBasal() -> Command<SimpleResultResponse> {
        simple(request: 0x2D, response: 0x8D, body: [0x2D])
    }

    // MARK: Priming retry

    /// 0x1D → 0x7D. Extra priming pulse after a failed safety check.
    public static func additionalPriming() -> Command<SimpleResultResponse> {
        simple(request: 0x1D, response: 0x7D, body: [0x1D])
    }

    // MARK: Settings

    /// 0x17 → 0x77. Max basal speed (`maxVolume == false`) or max bolus volume (`true`).
    public static func infusionThreshold(maxVolume: Bool, value: Double) throws -> Command<InfusionThresholdResponse> {
        let range: ClosedRange<Double> = maxVolume ? 0.05...25.0 : 0.05...15.0
        guard range.contains(value) else {
            throw ProtocolError.invalidValue("threshold \(value) out of \(range)")
        }
        let encoded = try encodeUnitCenti(value)
        return Command(
            requestOpcode: 0x17,
            expectedOpcode: 0x77,
            payload: [0x17, maxVolume ? 0x01 : 0x00, encoded[0], encoded[1]]
        ) { payload in
            guard payload.count >= 3 else {
                throw ProtocolError.truncated(expected: 3, actual: payload.count)
            }
            guard payload[0] == 0x77 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x77, actual: payload[0])
            }
            return InfusionThresholdResponse(type: payload[1], resultCode: payload[2])
        }
    }

    /// 0x15 → 0x75. Reminder thresholds: low insulin (type 0, 20...50 U) or expiry (type 1, 24...167 h).
    /// The reply carries no result byte; arrival is success.
    public static func noticeThreshold(type: UInt8, value: Int) throws -> Command<NoticeThresholdResponse> {
        let range: ClosedRange<Int> = type == 0 ? 20...50 : 24...167
        guard type == 0 || type == 1 else {
            throw ProtocolError.invalidValue("threshold type must be 0 or 1")
        }
        guard range.contains(value) else {
            throw ProtocolError.invalidValue("threshold value out of \(range)")
        }
        return Command(
            requestOpcode: 0x15,
            expectedOpcode: 0x75,
            payload: [0x15, type, UInt8(value)]
        ) { payload in
            guard payload.count >= 2 else {
                throw ProtocolError.truncated(expected: 2, actual: payload.count)
            }
            guard payload[0] == 0x75 else {
                throw ProtocolError.unexpectedOpcode(expected: 0x75, actual: payload[0])
            }
            return NoticeThresholdResponse(thresholdType: payload[1])
        }
    }

    // MARK: Alarms

    /// 0x43 → 0xA4 / 0xA5 / 0xA6. Snapshot of active alarms for one tier.
    public static func alarmSnapshot(tier: AlarmTier) -> Command<AlarmSnapshotResponse> {
        Command(
            requestOpcode: 0x43,
            expectedOpcode: tier.rawValue,
            payload: [0x43, tier.rawValue]
        ) { payload in
            guard payload.count >= 15 else {
                throw ProtocolError.truncated(expected: 15, actual: payload.count)
            }
            guard payload[0] == tier.rawValue else {
                throw ProtocolError.unexpectedOpcode(expected: tier.rawValue, actual: payload[0])
            }
            let supported = tier.supportedIndexes
            func flag(_ index: Int) -> Bool {
                supported.contains(index) && payload[index] != 0
            }
            return AlarmSnapshotResponse(
                tier: tier,
                infusing: payload[1] != 0,
                flags: AlarmFlags(
                    outOfInsulin: flag(2),
                    operatingLifeExpired: flag(3),
                    lowBattery: flag(4),
                    outOfRangeTemperature: flag(5),
                    autoOff: flag(6),
                    unconnectedBLE: flag(7),
                    patchAppIncomplete: flag(8),
                    startInsulin: flag(9),
                    selfDiagnosisFailed: flag(10),
                    patchExpired: flag(11),
                    patchError: flag(12),
                    occlusionDetected: flag(13),
                    userForcedTermination: flag(14)
                )
            )
        }
    }

    /// 0x47 → 0xA7. Clears an alarm.
    public static func alarmClear(alarmType: UInt8, cause: UInt8) throws -> Command<AlarmClearResponse> {
        guard cause <= 100 else {
            throw ProtocolError.invalidValue("cause out of 0...100")
        }
        return Command(
            requestOpcode: 0x47,
            expectedOpcode: 0xA7,
            payload: [0x47, alarmType, cause]
        ) { payload in
            guard payload.count >= 4 else {
                throw ProtocolError.truncated(expected: 4, actual: payload.count)
            }
            guard payload[0] == 0xA7 else {
                throw ProtocolError.unexpectedOpcode(expected: 0xA7, actual: payload[0])
            }
            return AlarmClearResponse(subId: payload[1], cause: payload[2], resultCode: payload[3])
        }
    }

    // MARK: - Helpers

    private static func simple(request: UInt8, response: UInt8, body: [UInt8]) -> Command<SimpleResultResponse> {
        Command(requestOpcode: request, expectedOpcode: response, payload: body) { payload in
            guard payload.count >= 2 else {
                throw ProtocolError.truncated(expected: 2, actual: payload.count)
            }
            guard payload[0] == response else {
                throw ProtocolError.unexpectedOpcode(expected: response, actual: payload[0])
            }
            return SimpleResultResponse(resultCode: payload[1])
        }
    }

    private static func decodePatchInfo(_ responses: [UInt8: [UInt8]]) throws -> PatchInfoResponse {
        guard let rpt1 = responses[0x93], let rpt2 = responses[0x94] else {
            throw ProtocolError.invalidValue("missing 0x93/0x94 report")
        }
        guard rpt1.count >= 15 else {
            throw ProtocolError.truncated(expected: 15, actual: rpt1.count)
        }
        guard rpt2.count >= 6 else {
            throw ProtocolError.truncated(expected: 6, actual: rpt2.count)
        }
        let serial = rpt1.ascii(2...14)
        let firmware = rpt2.ascii(2...5)
        let modelEnd = min(16, rpt2.count - 1)
        let model = modelEnd >= 11 ? rpt2.decimalString(11...modelEnd) : ""
        return PatchInfoResponse(
            serialResultCode: rpt1[1],
            serialNumber: serial,
            detailResultCode: rpt2[1],
            firmwareVersion: firmware,
            modelName: model
        )
    }
}
