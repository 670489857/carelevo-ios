import Foundation
import CoreBluetooth
import CareLevoKit

struct DiscoveredPatch: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}

enum BluetoothState: Equatable {
    case poweredOff
    case idle
    case scanning
    case connecting(String)
    case ready
    case failed(String)

    var title: String {
        switch self {
        case .poweredOff: return "蓝牙未开启"
        case .idle: return "未连接"
        case .scanning: return "正在搜索贴片"
        case let .connecting(name): return "正在连接 \(name)"
        case .ready: return "已连接"
        case let .failed(message): return "连接失败：\(message)"
        }
    }
}

/// CoreBluetooth central that exposes the pump as a byte-level transport.
final class BluetoothController: NSObject, ObservableObject, PumpTransport {

    @Published private(set) var state: BluetoothState = .idle
    @Published private(set) var devices: [DiscoveredPatch] = []
    @Published private(set) var connectedName: String?

    var connectedPeripheralID: UUID? { peripheral?.identifier }
    var isConnected: Bool { peripheral?.state == .connected && writeCharacteristic != nil }

    /// Called when the link drops, so the protocol client can fail its in-flight request.
    var onDisconnect: (() -> Void)?

    let frames: AsyncStream<[UInt8]>
    private let framesContinuation: AsyncStream<[UInt8]>.Continuation

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var peripherals: [UUID: CBPeripheral] = [:]

    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var discoverContinuation: CheckedContinuation<Void, Error>?
    private var writeContinuation: CheckedContinuation<Void, Error>?

    private let serviceUUID = CBUUID(string: CareLevo.serviceUUID)
    private let writeUUID = CBUUID(string: CareLevo.writeCharacteristicUUID)
    private let notifyUUID = CBUUID(string: CareLevo.notifyCharacteristicUUID)

    override init() {
        var continuation: AsyncStream<[UInt8]>.Continuation!
        self.frames = AsyncStream { continuation = $0 }
        self.framesContinuation = continuation
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: true]
        )
    }

    // MARK: Scanning

    func startScan() {
        guard central.state == .poweredOn else {
            state = .poweredOff
            return
        }
        devices.removeAll()
        state = .scanning
        central.scanForPeripherals(
            withServices: [serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func stopScan() {
        central.stopScan()
        if case .scanning = state { state = .idle }
    }

    // MARK: Connection

    func connect(_ device: DiscoveredPatch) async throws {
        guard let known = peripherals[device.id] else {
            throw ProtocolError.transport("device \(device.name) is no longer known")
        }
        central.stopScan()
        state = .connecting(device.name)
        peripheral = known
        known.delegate = self

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectContinuation = continuation
            central.connect(known, options: nil)
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            discoverContinuation = continuation
            known.discoverServices([serviceUUID])
        }

        state = .ready
        connectedName = known.name ?? device.name
    }

    func reconnect(peripheralID: UUID) async throws {
        guard central.state == .poweredOn else { throw ProtocolError.transport("bluetooth is off") }
        guard let known = central.retrievePeripherals(withIdentifiers: [peripheralID]).first else {
            throw ProtocolError.transport("patch is not known to this phone any more")
        }
        peripherals[peripheralID] = known
        state = .connecting(known.name ?? "贴片")
        peripheral = known
        known.delegate = self

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectContinuation = continuation
            central.connect(known, options: nil)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            discoverContinuation = continuation
            known.discoverServices([serviceUUID])
        }
        state = .ready
        connectedName = known.name ?? "贴片"
    }

    func disconnect() {
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
    }

    // MARK: PumpTransport

    func write(_ payload: [UInt8]) async throws {
        guard let peripheral, peripheral.state == .connected, let writeCharacteristic else {
            throw ProtocolError.notConnected
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeContinuation = continuation
            peripheral.writeValue(Data(payload), for: writeCharacteristic, type: .withResponse)
        }
    }

    // MARK: Continuation helpers

    private func resumeConnect(_ result: Result<Void, Error>) {
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeDiscover(_ result: Result<Void, Error>) {
        guard let continuation = discoverContinuation else { return }
        discoverContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeWrite(_ result: Result<Void, Error>) {
        guard let continuation = writeContinuation else { return }
        writeContinuation = nil
        continuation.resume(with: result)
    }

    private func failAll(_ error: Error) {
        resumeConnect(.failure(error))
        resumeDiscover(.failure(error))
        resumeNotify(.failure(error))
        resumeWrite(.failure(error))
    }
}

extension BluetoothController: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if case .poweredOff = state { state = .idle }
        case .poweredOff:
            state = .poweredOff
        default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        peripherals[peripheral.identifier] = peripheral
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "CareLevo 贴片"
        if let index = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[index] = DiscoveredPatch(id: peripheral.identifier, name: name, rssi: RSSI.intValue)
        } else {
            devices.append(DiscoveredPatch(id: peripheral.identifier, name: name, rssi: RSSI.intValue))
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        resumeConnect(.success(()))
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        state = .failed(error?.localizedDescription ?? "连接被拒绝")
        resumeConnect(.failure(error ?? ProtocolError.transport("connect failed")))
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        connectedName = nil
        state = .idle
        failAll(error ?? ProtocolError.disconnected)
        onDisconnect?()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            resumeDiscover(.failure(error))
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            resumeDiscover(.failure(ProtocolError.transport("service not found")))
            return
        }
        peripheral.discoverCharacteristics([writeUUID, notifyUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            resumeDiscover(.failure(error))
            return
        }
        writeCharacteristic = service.characteristics?.first(where: { $0.uuid == writeUUID })
        notifyCharacteristic = service.characteristics?.first(where: { $0.uuid == notifyUUID })
        guard let writeCharacteristic, let notifyCharacteristic else {
            resumeDiscover(.failure(ProtocolError.transport("characteristics not found")))
            return
        }
        _ = writeCharacteristic
        if notifyCharacteristic.isNotifying {
            resumeDiscover(.success(()))
        } else {
            peripheral.setNotifyValue(true, for: notifyCharacteristic)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic.uuid == notifyUUID else { return }
        if let error {
            resumeDiscover(.failure(error))
        } else {
            resumeDiscover(.success(()))
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, characteristic.uuid == notifyUUID, let data = characteristic.value else { return }
        framesContinuation.yield([UInt8](data))
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            resumeWrite(.failure(error))
        } else {
            resumeWrite(.success(()))
        }
    }
}
