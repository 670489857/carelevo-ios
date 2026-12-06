import XCTest
@testable import CareLevoKit

final class ProtocolTests: XCTestCase {

    // MARK: Checksum

    func testChecksumAccumulatesXOR() {
        XCTAssertEqual(xorChecksum([0x01, 0x02, 0x04], key: 0), 0x07)
        XCTAssertEqual(xorChecksum([0x01], key: 0x10), 0x11)
        XCTAssertEqual(xorChecksum([], key: 5), 5)
        XCTAssertEqual(xorChecksum([0xFF], key: 0), 0xFF)
    }

    func testHexParsing() throws {
        XCTAssertEqual(try bytesFromHex("0x1B 64 00 FF"), [0x1B, 0x64, 0x00, 0xFF])
        XCTAssertThrowsError(try bytesFromHex("ABC"))
    }

    // MARK: Unit encoding

    func testUnitCentiRounding() throws {
        XCTAssertEqual(try encodeUnitCenti(0.05), [0, 5])
        XCTAssertEqual(try encodeUnitCenti(1.0), [1, 0])
        XCTAssertEqual(try encodeUnitCenti(12.34), [12, 34])
        XCTAssertEqual(try encodeUnitCenti(0.125), [0, 13])   // HALF_UP on two decimals
        XCTAssertEqual(try encodeUnitCenti(15.0), [15, 0])
    }

    // MARK: MAC / auth

    func testMacAddressDecode() throws {
        let command = CareLevo.macAddress(key: 0x5A)
        XCTAssertEqual(command.encode(), [0x3B, 0x5A])

        let frame: [UInt8] = [0x9B, 0x94, 0xB2, 0x16, 0x1D, 0x2F, 0x6D, 0xAB]
        let response = try command.decoder(frame)
        XCTAssertEqual(response.macAddress, "94B2161D2F6D")
        XCTAssertEqual(response.checkSum, "AB")
        XCTAssertEqual(response.colonAddress, "94:b2:16:1d:2f:6d")
    }

    func testAppAuthEncodingAndResponse() throws {
        let command = CareLevo.appAuth(key: 0x7F)
        XCTAssertEqual(command.encode(), [0x4B, 0x7F])
        XCTAssertEqual(try command.decoder([0xBB, 0x00]).resultCode, 0)
        XCTAssertEqual(try command.decoder([0xBB, 0x03]).resultCode, 3)
        XCTAssertThrowsError(try command.decoder([0xBA, 0x00]))
    }

    // MARK: Time

    func testSetTimeEncodingUsesTwoDigitYearAndVolumeSplit() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 6, hour: 22, minute: 30, second: 5
        ))!

        let command = try CareLevo.setTime(subId: 1, volume: 250, aidMode: 0, date: date, timeZone: calendar.timeZone)
        let body = command.encode()
        XCTAssertEqual(Array(body.prefix(10)), [0x11, 0x01, 0x1A, 0x0C, 0x06, 0x16, 0x1E, 0x05, 0x02, 0x32])
        XCTAssertEqual(body[10], 0x00)
        XCTAssertEqual(try command.decoder([0x71, 0x00]).resultCode, 0)
    }

    func testSetTimeForPatchInfoIsMultiCommand() throws {
        let command = try CareLevo.setTimeForPatchInfo(volume: 300)
        XCTAssertEqual(command.requestOpcode, 0x11)
        XCTAssertEqual(command.expectedOpcodes, [0x93, 0x94])
        XCTAssertEqual(command.encode()[0], 0x11)
        XCTAssertEqual(command.encode()[1], 0x00)
    }

    // MARK: Patch info

    func testPatchInfoDecode() throws {
        // RPT1: opcode, result, 13 serial chars
        let serial = Array("CL30026010001".utf8)
        var rpt1: [UInt8] = [0x93, 0x00]
        rpt1 += serial
        XCTAssertEqual(rpt1.count, 15)

        // RPT2: opcode, result, 4 firmware chars, bytes 6..10 unused, bytes 11..15 decimal model
        var rpt2: [UInt8] = [0x94, 0x00]
        rpt2 += Array("0102".utf8)          // firmware
        rpt2 += [0x00, 0x00, 0x00, 0x00, 0x00] // bytes 6..10
        rpt2 += [0x01, 0x02, 0x03, 0x04, 0x05] // decimal -> "12345"

        let command = CareLevo.patchInfo()
        let response = try command.decoder([0x93: rpt1, 0x94: rpt2])
        XCTAssertEqual(response.serialNumber, "CL30026010001")
        XCTAssertEqual(response.firmwareVersion, "0102")
        XCTAssertEqual(response.modelName, "12345")
        XCTAssertTrue(response.isValid)
    }

    // MARK: Safety check

    func testSafetyCheckProgressAndTerminal() throws {
        let command = CareLevo.safetyCheck()
        XCTAssertEqual(command.encode(), [0x12])

        let progress = try command.decoder([0x72, 0x04, 0x00, 0x32])
        XCTAssertTrue(progress.isProgress)
        XCTAssertEqual(progress.insulinVolume, 50)
        XCTAssertEqual(progress.durationSeconds, 210)
        XCTAssertFalse(command.isTerminal(progress))

        let terminal = try command.decoder([0x72, 0x00, 0x00, 0x64, 0x02, 0x05])
        XCTAssertTrue(terminal.isSuccess)
        XCTAssertEqual(terminal.insulinVolume, 100)
        XCTAssertEqual(terminal.durationSeconds, 125)
        XCTAssertTrue(command.isTerminal(terminal))
    }

    // MARK: Infusion info

    func testInfusionInfoDecode() throws {
        var frame: [UInt8] = [0x91, 0x00]
        frame += [0x03, 0x08]          // running 3 h 08 min
        frame += [0x03, 0x00, 0x32]    // 300.50 U remaining
        frame += [0x0A, 0x05]          // basal total 10.05
        frame += [0x02, 0x07]          // bolus total 2.07
        frame += [0x01, 0x01]
        frame += [0x00, 0x00]
        frame += [0x00, 0x00]
        frame += [0x00, 0x01, 0x2C]    // real infused time

        let response = try CareLevo.infusionInfo().decoder(frame)
        XCTAssertEqual(response.runningMinutes, 188)
        XCTAssertEqual(response.insulinRemaining, 300.50)
        XCTAssertEqual(response.infusedTotalBasal, 10.05)
        XCTAssertEqual(response.infusedTotalBolus, 2.07)
        XCTAssertTrue(response.isDelivering)
    }

    // MARK: Alarms

    func testAlarmSnapshotMasksUnsupportedSlots() throws {
        var frame = [UInt8](repeating: 0, count: 15)
        frame[0] = 0xA4
        frame[1] = 0x01
        frame[2] = 0x01   // out of insulin (critical)
        frame[5] = 0x01   // temperature — advisory only, must be masked on critical
        frame[13] = 0x01  // occlusion (critical)

        let response = try CareLevo.alarmSnapshot(tier: .critical).decoder(frame)
        XCTAssertTrue(response.infusing)
        XCTAssertTrue(response.flags.outOfInsulin)
        XCTAssertFalse(response.flags.outOfRangeTemperature)
        XCTAssertTrue(response.flags.occlusionDetected)
    }

    func testAlarmClearDecode() throws {
        let command = try CareLevo.alarmClear(alarmType: 0x02, cause: 0x01)
        XCTAssertEqual(command.encode(), [0x47, 0x02, 0x01])
        let response = try command.decoder([0xA7, 0x00, 0x01, 0x00])
        XCTAssertEqual(response.subId, 0)
        XCTAssertEqual(response.cause, 1)
        XCTAssertEqual(response.resultCode, 0)
    }

    // MARK: Basal / stop / resume

    func testBasalProgramEncoding() throws {
        let command = try CareLevo.basalProgram(update: false, seqNo: 0, speeds: [0.5, 0.75, 1.0])
        XCTAssertEqual(command.requestOpcode, 0x13)
        XCTAssertEqual(command.expectedOpcode, 0x73)
        XCTAssertEqual(command.encode(), [0x13, 0x00, 0x00, 0x32, 0x00, 0x4B, 0x01, 0x00])

        let update = try CareLevo.basalProgram(update: true, seqNo: 2, speeds: [1.25])
        XCTAssertEqual(update.requestOpcode, 0x21)
        XCTAssertEqual(update.expectedOpcode, 0x81)
        XCTAssertEqual(update.encode(), [0x21, 0x02, 0x01, 0x19])
    }

    func testPumpStopEncoding() throws {
        let stop = try CareLevo.pumpStop(durationMinutes: 90)
        XCTAssertEqual(stop.encode(), [0x26, 0x01, 0x1E, 0x00])
        XCTAssertEqual(try stop.decoder([0x86, 0x00]).resultCode, 0)

        let longStop = try CareLevo.pumpStop(durationMinutes: 359)
        XCTAssertEqual(longStop.encode(), [0x26, 0x05, 0x3B, 0x00])
    }

    func testPumpResumeDecode() throws {
        let resume = try CareLevo.pumpResume()
        XCTAssertEqual(resume.encode(), [0x27, 0x01, 0x00])
        let response = try resume.decoder([0x87, 0x00, 0x01])
        XCTAssertEqual(response.resultCode, 0)
        XCTAssertEqual(response.mode, 1)
        XCTAssertEqual(response.subId, 0)
    }

    func testNeedleCommands() throws {
        XCTAssertEqual(CareLevo.needleStatus().encode(), [0x1A, 0x00])
        XCTAssertEqual(CareLevo.needleAck(success: true).encode(), [0x19, 0x00])
        XCTAssertEqual(CareLevo.needleAck(success: false).encode(), [0x19, 0x01])
        XCTAssertEqual(try CareLevo.needleStatus().decoder([0x79, 0x00]).resultCode, 0)
    }

    func testThresholdSetupLayout() throws {
        let command = try CareLevo.thresholdSetup(
            insulinRemains: 30, expiryHours: 116,
            maxBasal: 15.0, maxBolus: 25.0, buzzer: false
        )
        XCTAssertEqual(command.encode(), [0x1B, 0x1E, 0x74, 0x0F, 0x00, 0x19, 0x00, 0x00])
        XCTAssertEqual(command.expectedOpcode, 0x7B)
    }


    // MARK: Bolus & temp basal

    func testImmediateBolusEncodingAndCorrelation() throws {
        let command = try CareLevo.immediateBolus(actionId: 42, volume: 2.5)
        XCTAssertEqual(command.encode(), [0x24, 0x2A, 0x02, 0x32])

        var response: [UInt8] = [0x84, 0x2A, 0x00]
        response += [0x02, 0x1C]       // 2 min 28 s
        response += [0x03, 0x00, 0x32] // 300.50 U left
        let decoded = try command.decoder(response)
        XCTAssertEqual(decoded.actionId, 42)
        XCTAssertEqual(decoded.resultCode, 0)
        XCTAssertEqual(decoded.expectedCompletionSeconds, 148)
        XCTAssertEqual(decoded.remainingReservoirUnits, 300.50)

        var stale = response
        stale[1] = 0x2B
        XCTAssertThrowsError(try command.decoder(stale))
    }

    func testBolusCancelDecode() throws {
        let command = CareLevo.cancelBolus()
        XCTAssertEqual(command.encode(), [0x2C])
        let decoded = try command.decoder([0x8C, 0x00, 0x01, 0x2C])
        XCTAssertEqual(decoded.resultCode, 0)
        XCTAssertEqual(decoded.infusedAmount, 1.44)
    }

    func testTempBasalEncoding() throws {
        let command = try CareLevo.tempBasal(rate: 1.5, durationMinutes: 90)
        XCTAssertEqual(command.encode(), [0x23, 0x01, 0x32, 0x01, 0x1E, 0x00])
        XCTAssertEqual(try command.decoder([0x83, 0x00]).resultCode, 0)
    }

    func testTempBasalCancelAndPriming() throws {
        XCTAssertEqual(CareLevo.cancelTempBasal().encode(), [0x2D])
        XCTAssertEqual(try CareLevo.cancelTempBasal().decoder([0x8D, 0x03]).resultCode, 3)
        XCTAssertEqual(CareLevo.additionalPriming().encode(), [0x1D])
        XCTAssertEqual(try CareLevo.additionalPriming().decoder([0x7D, 0x00]).resultCode, 0)
    }


    func testExtendedBolusEncodingAndCancel() throws {
        let command = try CareLevo.extendedBolus(immediateDose: 1.5, extendedRate: 0.75, durationMinutes: 120)
        XCTAssertEqual(command.encode(), [0x25, 0x01, 0x32, 0x00, 0x4B, 0x02, 0x00])
        let decoded = try command.decoder([0x85, 0x00, 0x02, 0x1C])
        XCTAssertEqual(decoded.resultCode, 0)
        XCTAssertEqual(decoded.expectedTimeSeconds, 148)

        let cancel = CareLevo.cancelExtendedBolus()
        XCTAssertEqual(cancel.encode(), [0x29])
        XCTAssertEqual(try cancel.decoder([0x89, 0x00, 0x02, 0x05]).infusedAmount, 2.05)
    }

    func testPercentTempBasalEncoding() throws {
        let command = try CareLevo.tempBasalPercent(percent: 150, durationMinutes: 60)
        XCTAssertEqual(command.encode(), [0x23, 0x01, 0x32, 0x01, 0x00])
        XCTAssertEqual(try command.decoder([0x83, 0x00]).resultCode, 0)
    }

    func testThresholdSettings() throws {
        let basal = try CareLevo.infusionThreshold(maxVolume: false, value: 5.0)
        XCTAssertEqual(basal.encode(), [0x17, 0x00, 0x05, 0x00])
        XCTAssertEqual(try basal.decoder([0x77, 0x00, 0x00]).resultCode, 0)

        let bolus = try CareLevo.infusionThreshold(maxVolume: true, value: 10.0)
        XCTAssertEqual(bolus.encode(), [0x17, 0x01, 0x0A, 0x00])

        let low = try CareLevo.noticeThreshold(type: 0, value: 30)
        XCTAssertEqual(low.encode(), [0x15, 0x00, 0x1E])
        XCTAssertEqual(try low.decoder([0x75, 0x00]).thresholdType, 0)

        let expiry = try CareLevo.noticeThreshold(type: 1, value: 116)
        XCTAssertEqual(expiry.encode(), [0x15, 0x01, 0x74])
    }

    func testAlarmEntriesAndClearType() throws {
        var frame = [UInt8](repeating: 0, count: 15)
        frame[0] = 0xA4
        frame[1] = 0x01
        frame[2] = 0x01
        frame[13] = 0x01
        let snapshot = try CareLevo.alarmSnapshot(tier: .critical).decoder(frame)
        XCTAssertEqual(snapshot.activeEntries.count, 2)
        XCTAssertEqual(snapshot.activeEntries[0].causeCode, 0x01)
        XCTAssertEqual(snapshot.activeEntries[0].clearTypeByte, 0xA2)
        XCTAssertTrue(snapshot.activeEntries[0].isClearable)
    }

    func testDiscardAndBuzzer() throws {
        XCTAssertEqual(CareLevo.discardPatch().encode(), [0x36])
        XCTAssertEqual(try CareLevo.discardPatch().decoder([0x96, 0x00]).resultCode, 0)
        XCTAssertEqual(CareLevo.buzzer(use: true).encode(), [0x18, 0x01])
        XCTAssertEqual(try CareLevo.buzzer(use: false).decoder([0x78, 0x05]).resultCode, 5)
    }
}
