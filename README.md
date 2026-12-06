# CareLevo for iOS

把 AAPS 里 `pump/carelevo` 的驱动拆出来，做成一个独立的 iOS App：连接 CareLevo 贴片泵、完成配对与激活、读状态、暂停/恢复。**实验性项目，不是医疗器械，不要用于临床治疗。**

- 上游驱动：[nightscout/AndroidAPS · pump/carelevo](https://github.com/nightscout/AndroidAPS/tree/master/pump/carelevo)（AGPL-3.0）
- 本项目是它的衍生移植，同样以 **AGPL-3.0** 发布，见 `LICENSE`
- 与 CareMedi、Insulet、Nightscout 均无隶属关系；CareLevo 是其 respective 持有者的商标

## 已实现

| 模块 | 内容 |
|---|---|
| BLE | 按 Service `E1B40001-…` 扫描、连接、使能通知；写 `E1B40002-…`，收 `E1B40003-…` |
| 配对 | 0x3B 读 MAC（随机 key）→ XOR 校验 → 0x4B app-auth → 0x11/0x93+0x94 三轮重试读贴片信息 → 0x48 告警模式 → 0x1B 阈值 |
| 激活 | 0x12 安全自检（流式进度）→ 0x1A 装针状态（120 s 超时）→ 0x19 确认 → 10 s 后写基础率 |
| 基础率 | 激活时 24 段等速率 → 三次 0x13；之后可编辑 24 段并用 0x21 整天下发（各 8 段，seq 0/1/2） |
| 大剂量 | 0x24 即刻大剂量（actionId 回显校验）、0x2C 取消；0x25 双波（即刻 + 延长速率）、0x29 取消延长 |
| 临时基础率 | 0x23 绝对速率（带尾字节 0x00）或百分比模式（无尾字节）、0x2D 取消 |
| 状态 | 0x31 输注信息（余量 / 运行时长 / 累计基础与大剂量）；0x43 三档报警快照 |
| 补救 | 自检失败后 0x1D 追加排气，再重跑 0x12 自检 |
| 设置 | 0x17 基础率/大剂量上限；0x15 低胰岛素与到期提醒；0x18 蜂鸣器；0x11(subId=1) 校时 |
| 报警 | 三档快照逐条列出，0xA2/NOTICE 0xA3 类型 + cause 清除；WARNING 等条件解除 |
| 操作 | 0x26 暂停（30/60/120/300 min）、0x27 恢复、0x36 废弃、0x47 清报警 |
| 调试 | 内置通讯日志（时间戳 + 步骤） |

## 还没做

- CGM（Dexcom G7 / CareSens Air）与 Nightscout 上传（明确不做）
- 任何闭环算法（本项目不提供自动给药）
- 泵历史记录读取（协议没有可读的输注明细，只有累计值）
- 后台常驻刷新、通知、多语言

0.1 的目标是**把一片新贴片从装药走到开始按基础率输注**；0.2 补上了大剂量、临时基础率、24 段方案和自检失败补救；0.3 补齐泵侧剩余操作：双波、百分比临时基础率、限额/提醒设置、逐条报警清除、校时。

## 构建

要求 macOS + Xcode 16，或直接用 GitHub Actions 的 macOS runner（仓库已带 workflow）。

```bash
brew install xcodegen
cd CareLevoKit && swift test        # 协议单测
cd ..
xcodegen generate
xcodebuild -project CareLevo.xcodeproj -scheme CareLevo \
  -configuration Release -sdk iphoneos -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
```

CI 会把 `CareLevo.app` 打成 `Payload/` 再 zip 成 **未签名 IPA**，作为 artifact 上传。

## 自己签名安装

仓库产物是未签名 IPA，需要你自己的证书：

1. 用 Sideloadly / ESign / 爱思助手 / AltStore 选择 `CareLevo-unsigned.ipa`
2. 选择你的 Apple ID 或开发者证书，工具会自动重签并改 bundle id
3. 设备信任证书后打开 App

默认 bundle id 是 `com.carelevo.ios`。如果用自己的描述文件，把 `project.yml` 里的 `PRODUCT_BUNDLE_IDENTIFIER` 改成你 profile 里的 id，再重新构建。

iOS 不能像 Android 那样主动 `createBond`：第一次连接时由系统弹配对框，点“配对”即可；之后 iOS 会自己复用这个 bond。

## 使用顺序

1. 装药 50–300 U，排净气泡，记下实际装药量
2. 贴片按键唤醒 → App 搜索 → 连接（系统配对弹窗点“配对”）
3. 自动配对：读 MAC、鉴权、校时、读贴片信息、写阈值
4. 安全自检：贴片在桌面上针头朝下，等它顶出一滴并回报成功
5. 贴附、按压 10 秒
6. 装针：按贴片按钮推到底，App 等 0x79 回报，确认后 10 秒开始输注

## 风险

- 这是把厂商协议直接拿来用的 off-label 工具，厂商不会为它背书，出问题也没有官方支持
- 贴片激活、装针都会消耗耗材；自检失败可能报废一片
- 24 段基础率不是原子下发：三条命令中途失败时，贴片上可能留下半套方案，App 会提示失败但不会自动回滚
- 代码没有经过真实贴片的完整回归；第一次上真机建议先用废弃贴片走完流程，再上身体
- iOS 的 bond 复用只在系统层维护，换机、还原网络设置或删除 App 后可能需要重新配对
- **本项目不接入 CGM，也不上传 Nightscout；没有任何自动给药/闭环逻辑**

## 版本

- v0.3.0：双波大剂量、百分比临时基础率、限额/提醒设置、逐条报警清除、校时——泵侧操作面补齐
- v0.2.0：大剂量、临时基础率、24 段基础率、追加排气补救
- v0.1.0：连接、配对、激活、基础率、暂停/恢复/弃片

## 目录

```
CareLevoKit/          纯 Swift 协议层（可在 Linux/macOS 跑单测）
  Sources/            Bytes / Checksum / Commands / Client
  Tests/              协议编解码向量测试
CareLevoApp/          SwiftUI + CoreBluetooth
  BluetoothController.swift
  PumpSession.swift
  Views.swift
project.yml           XcodeGen 工程描述
.github/workflows/    macOS CI → 未签名 IPA
```
