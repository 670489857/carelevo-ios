import Foundation
import Combine
import CareLevoKit

struct PatchRecord: Codable, Equatable {
    var peripheralID: UUID
    var address: String
    var serial: String
    var firmware: String
    var model: String
    var fillUnits: Int
    var basalRate: Double
    var basalRates: [Double]? = nil
    var activatedAt: Date

    var hourlyRates: [Double] {
        if let basalRates, basalRates.count == 24 { return basalRates }
        return Array(repeating: basalRate, count: 24)
    }
}

@MainActor
final class PumpSession: ObservableObject {

    let bluetooth = BluetoothController()
    private let client: CareLevoClient
    private var cancellables = Set<AnyCancellable>()

    @Published private(set) var patch: PatchRecord?
    @Published private(set) var infusion: InfusionInfoResponse?
    @Published private(set) var alarmTitles: [String] = []
    @Published private(set) var safetyProgressSeconds: Int?
    @Published private(set) var isBusy = false
    @Published private(set) var logLines: [String] = []
    @Published private(set) var lastActionMessage: String?
    @Published var lastError: String?


    init() {
        let bluetooth = self.bluetooth
        self.client = CareLevoClient(transport: bluetooth)
        self.patch = Self.loadPatch()

        bluetooth.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        bluetooth.onDisconnect = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.client.abortPending(with: ProtocolError.disconnected)
                self.log("蓝牙断开")
            }
        }

        let client = self.client
        Task { await client.start() }
    }

    // MARK: Connection

    func connect(_ device: DiscoveredPatch) async {
        await run("连接贴片") {
            try await self.bluetooth.connect(device)
            self.log("已连接 \(device.name)")
            if self.patch == nil {
                return
            }
            // A stored patch being reconnected should refresh right away.
            await self.refresh()
        }
    }

    func reconnect() async {
        guard let patch else { return }
        await run("重新连接") {
            try await self.bluetooth.reconnect(peripheralID: patch.peripheralID)
            self.log("已重新连接贴片")
            await self.refresh()
        }
    }

    // MARK: Pairing & activation

    /// Factory-fresh patch: MAC read → XOR app-auth → set-time/patch-info → alarm mode → thresholds.
    func pair(volume: Int) async {
        guard bluetooth.isConnected else {
            lastError = "请先连接贴片"
            return
        }
        await run("配对贴片") {
            let key = UInt8.random(in: 0...255)
            let mac = try await self.request(CareLevo.macAddress(key: key), timeout: 10)
            let authKey = xorChecksum(try bytesFromHex(mac.macAddress + mac.checkSum), key: key)

            let auth = try await self.request(CareLevo.appAuth(key: authKey), timeout: 10)
            guard auth.isSuccess else {
                throw ProtocolError.invalidValue("app-auth 被拒绝，result=\(auth.resultCode)")
            }
            self.log("配对鉴权通过，贴片地址 \(mac.colonAddress)")

            var info: PatchInfoResponse?
            for round in 1...3 {
                do {
                    let command = try CareLevo.setTimeForPatchInfo(volume: volume)
                    let candidate = try await self.requestMulti(command, timeout: 12)
                    if candidate.isValid {
                        info = candidate
                        self.log("读到贴片信息：S/N \(candidate.serialNumber)，固件 \(candidate.firmwareVersion)")
                        break
                    }
                    self.log("贴片信息第 \(round) 轮无效，结果 \(candidate.serialResultCode)/\(candidate.detailResultCode)")
                } catch {
                    self.log("贴片信息第 \(round) 轮失败：\(error.localizedDescription)")
                }
            }
            guard let info else {
                throw ProtocolError.invalidValue("三轮都没有读到有效的贴片信息")
            }

            let alarm = try await self.request(CareLevo.alertAlarmSet(mode: 0), timeout: 10)
            guard alarm.isSuccess else { throw ProtocolError.invalidValue("告警模式设置失败 \(alarm.resultCode)") }

            let threshold = try CareLevo.thresholdSetup(
                insulinRemains: 30,
                expiryHours: 116,
                maxBasal: 15.0,
                maxBolus: 25.0,
                buzzer: true
            )
            let thresholdResult = try await self.request(threshold, timeout: 10)
            guard thresholdResult.isSuccess else { throw ProtocolError.invalidValue("阈值设置失败 \(thresholdResult.resultCode)") }

            guard let peripheralID = self.bluetooth.connectedPeripheralID else {
                throw ProtocolError.notConnected
            }
            let record = PatchRecord(
                peripheralID: peripheralID,
                address: mac.colonAddress,
                serial: info.serialNumber,
                firmware: info.firmwareVersion,
                model: info.modelName,
                fillUnits: volume,
                basalRate: 0,
                activatedAt: Date()
            )
            self.patch = record
            Self.savePatch(record)
            self.log("配对完成，等待安全自检")
        }
    }

    /// Runs the priming/self-check and streams progress frames.
    func runSafetyCheck() async {
        guard patch != nil else { return }
        safetyProgressSeconds = nil
        await run("安全自检") {
            for try await frame in await self.client.stream(CareLevo.safetyCheck()) {
                if frame.isProgress {
                    self.safetyProgressSeconds = frame.durationSeconds
                    self.log("自检中，预计 \(frame.durationSeconds) 秒")
                    continue
                }
                if frame.isSuccess {
                    self.safetyProgressSeconds = nil
                    self.log("自检通过，排出 \(frame.insulinVolume) U")
                    return
                }
                self.safetyProgressSeconds = nil
                throw ProtocolError.invalidValue("自检失败，result=\(frame.resultCode)")
            }
        }
    }

    /// Waits for the physical cannula insertion, acknowledges it, then programs the basal rate.
    func insertNeedleAndStart(basalRate: Double) async {
        guard patch != nil else { return }
        await run("装针并启动") {
            let status = try await self.request(CareLevo.needleStatus(), timeout: 120)
            guard status.isSuccess else {
                throw ProtocolError.invalidValue("装针未确认，result=\(status.resultCode)")
            }
            self.log("贴片报告装针成功")

            _ = try? await self.request(CareLevo.needleAck(success: true), timeout: 10)
            // The patch starts delivery ten seconds after the insertion report.
            try? await Task.sleep(nanoseconds: 10_000_000_000)

            try await self.programBasal(rates: Array(repeating: basalRate, count: 24), update: false)
            if var record = self.patch {
                record.basalRate = basalRate
                record.basalRates = Array(repeating: basalRate, count: 24)
                record.activatedAt = Date()
                self.patch = record
                Self.savePatch(record)
            }
            self.log("激活完成，基础率 \(String(format: "%.2f", basalRate)) U/h")
            await self.refresh()
        }
    }

    /// Initial program (0x13) or a full-day update (0x21): three writes, eight hourly rates each.
    private func programBasal(rates: [Double], update: Bool) async throws {
        guard rates.count == 24, rates.allSatisfy({ (0.05...15.0).contains($0) }) else {
            throw ProtocolError.invalidValue("基础率必须是 24 段，且每段在 0.05...15 U/h")
        }
        for seq in 0..<3 {
            let chunk = Array(rates[(seq * 8)..<(seq * 8 + 8)])
            let command = try CareLevo.basalProgram(update: update, seqNo: UInt8(seq), speeds: chunk)
            let result = try await request(command, timeout: 10)
            guard result.isSuccess else {
                throw ProtocolError.invalidValue("基础率第 \(seq) 段被拒绝，result=\(result.resultCode)")
            }
            self.log("基础率程序 \(seq + 1)/3 写入成功")
        }
    }

    /// Rewrites the whole day (0x21 update). Refreshes the stored profile on success.
    func applyBasalProfile(rates: [Double]) async {
        await run("下发基础率方案") {
            try await self.programBasal(rates: rates, update: true)
            if var record = self.patch {
                record.basalRates = rates
                record.basalRate = rates.first ?? record.basalRate
                self.patch = record
                Self.savePatch(record)
            }
            self.lastActionMessage = "24 段基础率已下发"
            self.log("基础率方案已更新")
        }
    }

    // MARK: Bolus & temp basal

    func deliverBolus(units: Double) async {
        await run("大剂量") {
            let actionId = UInt8.random(in: 1...255)
            let command = try CareLevo.immediateBolus(actionId: actionId, volume: units)
            let result = try await self.request(command, timeout: 20)
            guard result.resultCode == 0 else {
                throw ProtocolError.invalidValue("大剂量被拒绝，result=\(result.resultCode)")
            }
            let minutes = result.expectedCompletionSeconds / 60
            let seconds = result.expectedCompletionSeconds % 60
            self.lastActionMessage = "已下达 \(String(format: "%.2f", units)) U，预计 \(minutes) 分 \(seconds) 秒，剩余 \(String(format: "%.2f", result.remainingReservoirUnits)) U"
            self.log(self.lastActionMessage ?? "大剂量已下达")
            await self.refresh()
        }
    }

    func cancelBolus() async {
        await run("取消大剂量") {
            let result = try await self.request(CareLevo.cancelBolus(), timeout: 10)
            guard result.resultCode == 0 else {
                throw ProtocolError.invalidValue("取消失败，result=\(result.resultCode)")
            }
            self.lastActionMessage = "大剂量已取消，取消前已输注 \(String(format: "%.2f", result.infusedAmount)) U"
            self.log(self.lastActionMessage ?? "大剂量已取消")
            await self.refresh()
        }
    }

    func startTempBasal(rate: Double, minutes: Int) async {
        await run("临时基础率") {
            let command = try CareLevo.tempBasal(rate: rate, durationMinutes: minutes)
            let result = try await self.request(command, timeout: 10)
            guard result.isSuccess else {
                throw ProtocolError.invalidValue("临时基础率被拒绝，result=\(result.resultCode)")
            }
            self.lastActionMessage = "临时基础率 \(String(format: "%.2f", rate)) U/h，持续 \(minutes) 分钟"
            self.log(self.lastActionMessage ?? "临时基础率已开始")
            await self.refresh()
        }
    }

    func cancelTempBasal() async {
        await run("取消临时基础率") {
            let result = try await self.request(CareLevo.cancelTempBasal(), timeout: 10)
            guard result.isSuccess else {
                throw ProtocolError.invalidValue("取消失败，result=\(result.resultCode)")
            }
            self.lastActionMessage = "临时基础率已取消"
            self.log("临时基础率已取消")
            await self.refresh()
        }
    }

    /// Extra priming pulse, then a fresh safety-check attempt.
    func additionalPrimingAndRetry() async {
        await run("追加排气") {
            let result = try await self.request(CareLevo.additionalPriming(), timeout: 15)
            guard result.isSuccess else {
                throw ProtocolError.invalidValue("追加排气被拒绝，result=\(result.resultCode)")
            }
            self.log("追加排气已下达，等待 8 秒")
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self.lastActionMessage = "追加排气完成"
        }
        if lastError == nil {
            await runSafetyCheck()
        }
    }

    // MARK: Status

    func refresh() async {
        guard bluetooth.isConnected, patch != nil else { return }
        do {
            let info = try await request(CareLevo.infusionInfo(), timeout: 10)
            infusion = info
            log("状态刷新：剩余 \(String(format: "%.2f", info.insulinRemaining)) U，已运行 \(info.runningMinutes) 分钟")
        } catch {
            log("状态读取失败：\(short(error))")
        }

        var titles: [String] = []
        for tier in AlarmTier.allCases {
            if let snapshot = try? await request(CareLevo.alarmSnapshot(tier: tier), timeout: 10) {
                titles += snapshot.flags.activeTitles
            }
        }
        alarmTitles = Array(Set(titles)).sorted()
    }

    func suspend(minutes: Int) async {
        await run("暂停输注") {
            let result = try await self.request(try CareLevo.pumpStop(durationMinutes: minutes), timeout: 10)
            guard result.isSuccess else { throw ProtocolError.invalidValue("暂停失败 \(result.resultCode)") }
            self.log("已暂停 \(minutes) 分钟")
            await self.refresh()
        }
    }

    func resume() async {
        await run("恢复输注") {
            let result = try await self.request(try CareLevo.pumpResume(), timeout: 10)
            guard result.resultCode == 0 else {
                throw ProtocolError.invalidValue("恢复失败 \(result.resultCode)")
            }
            self.log("已恢复输注")
            await self.refresh()
        }
    }

    func clearAlarm() async {
        guard !alarmTitles.isEmpty else { return }
        await run("清除报警") {
            let result = try await self.request(try CareLevo.alarmClear(alarmType: 0x02, cause: 0x01), timeout: 10)
            guard result.resultCode == 0 else { throw ProtocolError.invalidValue("清除失败 \(result.resultCode)") }
            self.log("报警已清除")
            await self.refresh()
        }
    }

    func discardPatch() async {
        await run("废弃贴片") {
            if self.bluetooth.isConnected {
                let result = try await self.request(CareLevo.discardPatch(), timeout: 10)
                guard result.isSuccess else {
                    throw ProtocolError.invalidValue("贴片拒绝废弃，result=\(result.resultCode)")
                }
            }
            self.patch = nil
            self.infusion = nil
            self.alarmTitles = []
            Self.savePatch(nil)
            self.bluetooth.disconnect()
            self.log("贴片已废弃")
        }
    }

    // MARK: Helpers

    private func run(_ label: String, _ operation: @escaping @MainActor () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        lastActionMessage = nil
        log(label + "开始")
        defer { isBusy = false }
        do {
            try await operation()
        } catch {
            lastError = short(error)
            log(label + "失败：" + short(error))
        }
    }

    private func request<R>(_ command: Command<R>, timeout: TimeInterval) async throws -> R {
        do {
            return try await withTimeout(timeout) { try await self.client.request(command) }
        } catch {
            if let protocolError = error as? ProtocolError, protocolError == .timeout {
                await client.abortPending(with: protocolError)
            }
            throw error
        }
    }

    private func requestMulti<R>(_ command: MultiCommand<R>, timeout: TimeInterval) async throws -> R {
        do {
            return try await withTimeout(timeout) { try await self.client.requestMulti(command) }
        } catch {
            if let protocolError = error as? ProtocolError, protocolError == .timeout {
                await client.abortPending(with: protocolError)
            }
            throw error
        }
    }

    private func short(_ error: Error) -> String {
        if let protocolError = error as? ProtocolError {
            return protocolError.description
        }
        return error.localizedDescription
    }

    private func log(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        logLines.append("\(formatter.string(from: Date()))  \(line)")
        if logLines.count > 200 {
            logLines.removeFirst(logLines.count - 200)
        }
    }

    // MARK: Persistence

    private static func loadPatch() -> PatchRecord? {
        guard let data = UserDefaults.standard.data(forKey: "carelevo.patch.record") else { return nil }
        return try? JSONDecoder().decode(PatchRecord.self, from: data)
    }

    private static func savePatch(_ record: PatchRecord?) {
        guard let record else {
            UserDefaults.standard.removeObject(forKey: "carelevo.patch.record")
            return
        }
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: "carelevo.patch.record")
        }
    }
}
