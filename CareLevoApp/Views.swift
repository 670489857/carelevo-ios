import SwiftUI
import CareLevoKit

struct ContentView: View {

    @StateObject private var session = PumpSession()
    @State private var showActivation = false
    @State private var showLog = false
    @State private var showBolus = false
    @State private var showTempBasal = false
    @State private var showBasalProfile = false
    @State private var showSettings = false
    @State private var showAlarms = false
    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusCard
                    if let patch = session.patch {
                        patchCard(patch)
                        controlCard
                    } else {
                        emptyCard
                    }
                    if let error = session.lastError {
                        errorBanner(error)
                    }
                }
                .padding(20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("CareLevo")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("设置")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showLog = true
                    } label: {
                        Image(systemName: "text.alignleft")
                    }
                    .accessibilityLabel("通讯日志")
                }
            }
            .sheet(isPresented: $showLog) {
                LogView(session: session)
            }
            .sheet(isPresented: $showActivation) {
                ActivationView(session: session)
            }
            .sheet(isPresented: $showBolus) {
                BolusSheet(session: session)
            }
            .sheet(isPresented: $showTempBasal) {
                TempBasalSheet(session: session)
            }
            .sheet(isPresented: $showBasalProfile) {
                BasalProfileSheet(session: session)
            }
            .sheet(isPresented: $showSettings) {
                SettingsSheet(session: session)
            }
            .sheet(isPresented: $showAlarms) {
                AlarmsSheet(session: session)
            }
            .confirmationDialog("废弃这片贴片？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("废弃贴片", role: .destructive) {
                    Task { await session.discardPatch() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("贴片会停止输注并被注销，本机记录同时清除。此操作不可撤销。")
            }
        }
    }

    // MARK: Cards

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(session.bluetooth.state.title)
                    .font(.headline)
                Spacer()
                if session.isBusy || session.bluetooth.state == .scanning {
                    ProgressView()
                }
            }
            if let patch = session.patch {
                HStack(spacing: 6) {
                    Text("S/N \(patch.serial)")
                    Text("·")
                    Text("固件 \(patch.firmware)")
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                Text("还没有绑定贴片")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(cardBackground)
    }

    private var emptyCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "sensor.tag.radiowaves.forward")
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.teal)
            Text("开始激活一片新贴片")
                .font(.title3.weight(.semibold))
            Text("先装药、连接贴片，再依次完成自检、贴附与装针。全过程约 5 分钟。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                showActivation = true
            } label: {
                Text("开始激活")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(session.bluetooth.state == .poweredOff)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(cardBackground)
    }

    private func patchCard(_ patch: PatchRecord) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("贴片状态")
                .font(.headline)

            HStack(spacing: 12) {
                metric(
                    title: "剩余胰岛素",
                    value: session.infusion.map { String(format: "%.2f U", $0.insulinRemaining) } ?? "—"
                )
                metric(
                    title: "已运行",
                    value: session.infusion.map { duration(minutes: $0.runningMinutes) } ?? "—"
                )
            }

            HStack(spacing: 12) {
                metric(
                    title: "基础累计",
                    value: session.infusion.map { String(format: "%.2f U", $0.infusedTotalBasal) } ?? "—"
                )
                metric(
                    title: "大剂量累计",
                    value: session.infusion.map { String(format: "%.2f U", $0.infusedTotalBolus) } ?? "—"
                )
            }

            Divider()

            HStack {
                Text("基础率")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(basalSummary(patch))
            }
            .font(.subheadline)

            HStack {
                Text("激活时间")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(patch.activatedAt, style: .date)
                Text(patch.activatedAt, style: .time)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            if !session.alarmTitles.isEmpty {
                Divider()
                ForEach(session.alarmTitles, id: \.self) { title in
                    Label(title, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private var controlCard: some View {
        VStack(spacing: 12) {
            if !session.bluetooth.isConnected {
                Button {
                    Task { await session.reconnect() }
                } label: {
                    Label("重新连接贴片", systemImage: "antenna.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .disabled(session.isBusy)
            }

            Button {
                Task { await session.refresh() }
            } label: {
                Label("刷新状态", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(session.isBusy || !session.bluetooth.isConnected)

            HStack(spacing: 12) {
                Button {
                    showBolus = true
                } label: {
                    Label("大剂量", systemImage: "syringe")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(session.isBusy || !session.bluetooth.isConnected)

                Button {
                    showTempBasal = true
                } label: {
                    Label("临时基础率", systemImage: "clock.arrow.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(session.isBusy || !session.bluetooth.isConnected)
            }

            Button {
                showBasalProfile = true
            } label: {
                Label("基础率方案（24 段）", systemImage: "chart.bar")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(session.isBusy || !session.bluetooth.isConnected)

            HStack(spacing: 12) {
                Menu {
                    Button("30 分钟") { Task { await session.suspend(minutes: 30) } }
                    Button("60 分钟") { Task { await session.suspend(minutes: 60) } }
                    Button("120 分钟") { Task { await session.suspend(minutes: 120) } }
                    Button("300 分钟") { Task { await session.suspend(minutes: 300) } }
                } label: {
                    Label("暂停输注", systemImage: "pause.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(session.isBusy || !session.bluetooth.isConnected)

                Button {
                    Task { await session.resume() }
                } label: {
                    Label("恢复输注", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(session.isBusy || !session.bluetooth.isConnected)
            }

            if !session.alarms.isEmpty {
                Button {
                    showAlarms = true
                } label: {
                    Label("查看报警（\(session.alarms.count)）", systemImage: "bell.slash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(session.isBusy)
            }

            Button(role: .destructive) {
                confirmDiscard = true
            } label: {
                Label("废弃贴片", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(session.isBusy)
        }
        .padding(18)
        .background(cardBackground)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: Helpers

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
    }

    private var statusColor: Color {
        switch session.bluetooth.state {
        case .ready: return .green
        case .scanning, .connecting: return .orange
        case .failed, .poweredOff: return .red
        case .idle: return .gray
        }
    }

    private func metric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func basalSummary(_ patch: PatchRecord) -> String {
        let rates = patch.hourlyRates
        guard let min = rates.min(), let max = rates.max() else { return "未设置" }
        if max == min {
            return String(format: "%.2f U/h", min)
        }
        return String(format: "%.2f–%.2f U/h（24 段）", min, max)
    }

    private func duration(minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 {
            return "\(hours) 小时 \(mins) 分"
        }
        return "\(mins) 分"
    }
}

// MARK: - Log

struct LogView: View {
    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(session.logLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(16)
            }
            .navigationTitle("通讯日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .overlay {
                if session.logLines.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "text.alignleft")
                            .font(.title2)
                        Text("暂无日志")
                            .font(.footnote)
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Activation

struct ActivationView: View {

    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    @State private var step = 0
    @State private var volume = 100
    @State private var basalRate = 0.50
    @State private var didComplete = false

    private let totalSteps = 5

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                ProgressView(value: Double(step + 1), total: Double(totalSteps))
                    .tint(.teal)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        stepContent
                        if let error = session.lastError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                actionButton
            }
            .padding(24)
            .navigationTitle("激活新贴片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .disabled(session.isBusy)
                }
            }
            .alert("激活完成", isPresented: $didComplete) {
                Button("好") { dismiss() }
            } message: {
                Text("贴片已开始按 \(String(format: "%.2f", basalRate)) U/h 输注。")
            }
        }
        .interactiveDismissDisabled(session.isBusy)
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case 0: prepareStep
        case 1: connectStep
        case 2: safetyStep
        case 3: attachStep
        default: needleStep
        }
    }

    private var prepareStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("装药与参数")
                .font(.title3.weight(.semibold))
            Text("用注射器向贴片注入 U-100 速效胰岛素，排净气泡。装药量 50–300 U，必须与贴片实际注入量一致。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Stepper(value: $volume, in: 50...300, step: 10) {
                HStack {
                    Text("装药量")
                    Spacer()
                    Text("\(volume) U")
                        .monospacedDigit()
                        .foregroundStyle(.teal)
                }
            }

            Stepper(value: $basalRate, in: 0.05...15.0, step: 0.05) {
                HStack {
                    Text("基础率")
                    Spacer()
                    Text(String(format: "%.2f U/h", basalRate))
                        .monospacedDigit()
                        .foregroundStyle(.teal)
                }
            }
            Text("第一版只写入一条 24 小时等速率的基础率程序；分段基础率、大剂量和闭环算法还没做。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var connectStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接贴片")
                .font(.title3.weight(.semibold))
            Text("撕开贴片包装，按住按键直到指示灯闪烁，然后点下面的按钮搜索。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if session.bluetooth.devices.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在搜索附近的 CareLevo 贴片…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                ForEach(session.bluetooth.devices) { device in
                    Button {
                        Task {
                            await session.connect(device)
                            if session.patch == nil {
                                await session.pair(volume: volume)
                            }
                            if session.lastError == nil, session.patch != nil {
                                step = 2
                            }
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(.subheadline.weight(.medium))
                                Text("信号 \(device.rssi) dBm")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isBusy)
                }
            }
        }
        .onAppear {
            if !session.bluetooth.isConnected {
                session.bluetooth.startScan()
            }
        }
        .onDisappear {
            session.bluetooth.stopScan()
        }
    }

    private var safetyStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("安全自检")
                .font(.title3.weight(.semibold))
            Text("贴片会顶出一小滴胰岛素并做管路自检。把贴片放在干净的桌面上，针头朝下，不要贴到身体上。")
                .font(.footnote)
                .foregroundStyle(.secondary)

            if let seconds = session.safetyProgressSeconds {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("自检进行中，约 \(seconds) 秒")
                        .font(.footnote)
                }
            } else {
                Label("等待开始", systemImage: "checkmark.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var attachStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("贴附")
                .font(.title3.weight(.semibold))
            Text("擦干皮肤，避开腰带、疤痕和胰岛素吸收不均的部位。撕掉背胶，贴稳后按压 10 秒，确保四周没有翘边。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Label("贴附完成后，再进入装针步骤", systemImage: "hand.point.up.left")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var needleStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("装针")
                .font(.title3.weight(.semibold))
            Text("按下贴片上的装针按钮，把针座推到底。贴片检测到装针成功后会回报，最长等待 120 秒。之后 10 秒开始按设定基础率输注。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if session.isBusy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("等待贴片回报装针结果…")
                        .font(.footnote)
                }
            }
            if session.lastError != nil {
                Button("追加排气后重试自检") {
                    Task {
                        await session.additionalPrimingAndRetry()
                        if session.lastError == nil { step = 3 }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(session.isBusy)
            }
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch step {
        case 0:
            Button("下一步：连接贴片") { step = 1 }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .frame(maxWidth: .infinity)
        case 1:
            Button("重新搜索") { session.bluetooth.startScan() }
                .buttonStyle(.bordered)
                .disabled(session.isBusy)
        case 2:
            Button {
                Task {
                    await session.runSafetyCheck()
                    if session.lastError == nil { step = 3 }
                }
            } label: {
                Text(session.safetyProgressSeconds == nil ? "开始自检" : "自检中…")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(session.isBusy)
        case 3:
            Button("已贴好，下一步：装针") { step = 4 }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .frame(maxWidth: .infinity)
        default:
            Button {
                Task {
                    await session.insertNeedleAndStart(basalRate: basalRate)
                    if session.lastError == nil {
                        didComplete = true
                    }
                }
            } label: {
                Text(session.isBusy ? "等待装针回报…" : "开始装针并启动")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(session.isBusy)
        }
    }
}

// MARK: - Bolus

struct BolusSheet: View {
    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    @State private var units = 1.00
    @State private var dualWave = false
    @State private var extendedUnits = 2.00
    @State private var durationMinutes = 120
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("剂量") {
                    Stepper(value: $units, in: 0.05...25.0, step: 0.05) {
                        HStack {
                            Text("大剂量")
                            Spacer()
                            Text(String(format: "%.2f U", units))
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    Text("贴片激活时写入的单次上限是 25 U；超过会被拒绝。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Toggle("双波（即刻 + 延长）", isOn: $dualWave)

                    if dualWave {
                        Stepper(value: $extendedUnits, in: 0.05...25.0, step: 0.05) {
                            HStack {
                                Text("延长总量")
                                Spacer()
                                Text(String(format: "%.2f U", extendedUnits))
                                    .monospacedDigit()
                                    .foregroundStyle(.teal)
                            }
                        }
                        Stepper(value: $durationMinutes, in: 30...480, step: 30) {
                            HStack {
                                Text("延长时长")
                                Spacer()
                                Text("\(durationMinutes / 60) 小时 \(durationMinutes % 60) 分")
                                    .monospacedDigit()
                                    .foregroundStyle(.teal)
                            }
                        }
                        Text("延长速率 = 总量 ÷ 时长；协议按 U/h 下发，四舍五入到 0.01。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button {
                        confirm = true
                    } label: {
                        Label("立即输注", systemImage: "syringe.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)

                    Button(role: .destructive) {
                        Task {
                            if dualWave {
                                await session.cancelExtendedBolus()
                            } else {
                                await session.cancelBolus()
                            }
                        }
                    } label: {
                        Label(dualWave ? "取消双波延长段" : "取消正在进行的输注", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)
                }

                if let message = session.lastActionMessage {
                    Section { Text(message).font(.footnote) }
                }
                if let error = session.lastError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("大剂量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmationDialog(
                dualWave
                    ? "确认双波 \(String(format: "%.2f", units)) U + 延长 \(String(format: "%.2f", extendedUnits)) U？"
                    : "确认输注 \(String(format: "%.2f", units)) U？",
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("确认输注") {
                    Task {
                        if dualWave {
                            await session.deliverExtendedBolus(
                                immediate: units,
                                extendedUnits: extendedUnits,
                                minutes: durationMinutes
                            )
                        } else {
                            await session.deliverBolus(units: units)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("大剂量会立即开始输注，请在身体状态和血糖确认后再操作。")
            }
        }
    }
}

// MARK: - Temp basal

struct TempBasalSheet: View {
    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    @State private var rate = 1.00
    @State private var usePercent = false
    @State private var percent = 100.0
    @State private var minutes = 120
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("参数") {
                    Toggle("按方案百分比", isOn: $usePercent)
                    if usePercent {
                        Stepper(value: $percent, in: 0...200, step: 5) {
                            HStack {
                                Text("百分比")
                                Spacer()
                                Text(String(format: "%.0f%%", percent))
                                    .monospacedDigit()
                                    .foregroundStyle(.teal)
                            }
                        }
                    } else {
                        Stepper(value: $rate, in: 0.05...15.0, step: 0.05) {
                        HStack {
                            Text("速率")
                            Spacer()
                            Text(String(format: "%.2f U/h", rate))
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                        }
                    }
                    Stepper(value: $minutes, in: 30...1440, step: 30) {
                        HStack {
                            Text("持续")
                            Spacer()
                            Text("\(minutes / 60) 小时 \(minutes % 60) 分")
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    Text(usePercent
                         ? "按当前方案基础率的百分比下发（100% = 原方案），到时自动回到方案基础率。"
                         : "按绝对速率下发，不是百分比；到时贴片会自动回到方案基础率。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        confirm = true
                    } label: {
                        Label("开始临时基础率", systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)

                    Button(role: .destructive) {
                        Task { await session.cancelTempBasal() }
                    } label: {
                        Label("取消当前临时基础率", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)
                }

                if let message = session.lastActionMessage {
                    Section { Text(message).font(.footnote) }
                }
                if let error = session.lastError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("临时基础率")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmationDialog(
                usePercent
                    ? "确认 \(String(format: "%.0f%%", percent)) 持续 \(minutes) 分钟？"
                    : "确认 \(String(format: "%.2f", rate)) U/h 持续 \(minutes) 分钟？",
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("确认下发") {
                    Task {
                        if usePercent {
                            await session.startTempBasalPercent(percent: percent, minutes: minutes)
                        } else {
                            await session.startTempBasal(rate: rate, minutes: minutes)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

// MARK: - Basal profile

struct BasalProfileSheet: View {
    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    @State private var rates = Array(repeating: 0.50, count: 24)
    @State private var confirm = false

    var body: some View {
        NavigationStack {
            Form {
                Section("24 段基础率（U/h）") {
                    ForEach(0..<24, id: \.self) { hour in
                        Stepper(value: $rates[hour], in: 0.05...15.0, step: 0.05) {
                            HStack(spacing: 6) {
                                Text(String(format: "%02d:00–%02d:00", hour, (hour + 1) % 24))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.2f", rates[hour]))
                                    .monospacedDigit()
                                    .foregroundStyle(.teal)
                            }
                        }
                    }
                }

                Section {
                    Button("把第一段复制到全天") {
                        rates = Array(repeating: rates[0], count: 24)
                    }
                    Text("下发会覆盖贴片里现有的一整天方案，三段写入必须全部成功；中途失败时贴片可能保留旧方案。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        confirm = true
                    } label: {
                        Label("下发 24 段方案", systemImage: "arrow.up.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)
                }

                if let error = session.lastError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("基础率方案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if let patch = session.patch {
                    rates = patch.hourlyRates
                }
            }
            .confirmationDialog(
                "确认下发 24 段基础率？",
                isPresented: $confirm,
                titleVisibility: .visible
            ) {
                Button("确认下发") {
                    Task { await session.applyBasalProfile(rates: rates) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这会重写贴片当前的整套基础率，低血糖风险请自行评估。")
            }
        }
    }
}

// MARK: - Settings

struct SettingsSheet: View {
    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    @State private var maxBasal = 15.0
    @State private var maxBolus = 25.0
    @State private var lowInsulin = 30
    @State private var expiryHours = 116
    @State private var buzzer = true

    var body: some View {
        NavigationStack {
            Form {
                Section("贴片限额") {
                    Stepper(value: $maxBasal, in: 0.05...15.0, step: 0.05) {
                        HStack {
                            Text("基础率上限")
                            Spacer()
                            Text(String(format: "%.2f U/h", maxBasal))
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    Stepper(value: $maxBolus, in: 0.05...25.0, step: 0.05) {
                        HStack {
                            Text("单次大剂量上限")
                            Spacer()
                            Text(String(format: "%.2f U", maxBolus))
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    Text("这两个值同时决定贴片会拒绝多大的基础率与大剂量，下发前请按医嘱核对。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("提醒") {
                    Stepper(value: $lowInsulin, in: 20...50, step: 1) {
                        HStack {
                            Text("低胰岛素提醒")
                            Spacer()
                            Text("\(lowInsulin) U")
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    Stepper(value: $expiryHours, in: 24...167, step: 4) {
                        HStack {
                            Text("到期提醒")
                            Spacer()
                            Text("\(expiryHours) 小时")
                                .monospacedDigit()
                                .foregroundStyle(.teal)
                        }
                    }
                    Toggle("蜂鸣器提醒", isOn: $buzzer)
                }

                Section("通道") {
                    Button {
                        Task { await session.syncTime() }
                    } label: {
                        Label("同步贴片时间", systemImage: "clock")
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)
                    Text("跨时区、夏令时或贴片时间漂移时用这里校准；激活配对时已经校过一次。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        Task {
                            await session.applySettings(PumpSettings(
                                lowInsulinNotice: lowInsulin,
                                expiryHours: expiryHours,
                                maxBasal: maxBasal,
                                maxBolus: maxBolus,
                                buzzer: buzzer
                            ))
                        }
                    } label: {
                        Label("写入贴片", systemImage: "arrow.up.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)
                }

                if let message = session.lastActionMessage {
                    Section { Text(message).font(.footnote) }
                }
                if let error = session.lastError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("贴片设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                let settings = session.settings
                maxBasal = settings.maxBasal
                maxBolus = settings.maxBolus
                lowInsulin = settings.lowInsulinNotice
                expiryHours = settings.expiryHours
                buzzer = settings.buzzer
            }
        }
    }
}

// MARK: - Alarms

struct AlarmsSheet: View {
    @ObservedObject var session: PumpSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if session.alarms.isEmpty {
                    Text("当前没有活动报警")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(session.alarms) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(tierLabel(item.entry.tier))
                                    .font(.caption2)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(tint(item.entry.tier).opacity(0.15), in: Capsule())
                                    .foregroundStyle(tint(item.entry.tier))
                            }
                            HStack {
                                Text(item.entry.isClearable ? "可手动清除" : "条件解除后自动消失")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if item.entry.isClearable {
                                    Button("清除") {
                                        Task { await session.clearAlarm(item) }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(session.isBusy)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if let error = session.lastError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("活动报警")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await session.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(session.isBusy || !session.bluetooth.isConnected)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func tierLabel(_ tier: AlarmTier) -> String {
        switch tier {
        case .critical: return "严重"
        case .advisory: return "提醒"
        case .notification: return "通知"
        }
    }

    private func tint(_ tier: AlarmTier) -> Color {
        switch tier {
        case .critical: return .red
        case .advisory: return .orange
        case .notification: return .blue
        }
    }
}
