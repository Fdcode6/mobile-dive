import SwiftUI
import UIKit

/// 引导流程：配对本机 → 检查控制通道 → 配置火山引擎。
struct FlightGuide: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var device: FlightModel
    @ObservedObject private var language = LanguageStore.shared
    let finish: () -> Void
    let test: () -> Void
    /// 打开火山引擎配置页。
    let configure: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var scene
    @State private var showingDetails = false
    @State private var recheck = false
    private var busy: Bool { device.pairing || device.busy || model.phase != .idle || model.signingIn }
    private var repair: Bool { model.needsPairing || device.repairSuggested }
    private var fault: FlightFault? { busy ? nil : device.fault ?? model.fault }
    private var report: String { device.fault != nil ? device.report : model.report }
    private var error: Bool { fault != nil }
    private var offer: Bool { model.supportStep == .offer && !busy && !error }
    private var verified: Bool { !repair && model.readyForLogin && !busy && !error }
    private var complete: Bool { verified && model.signedIn }
    private var step: Int { !device.paired || device.pairing || repair ? 1 : (verified ? 3 : 2) }
    private var title: String {
        if device.pairing || device.busy { return L(device.title) }
        if let fault { return L(fault.title) }
        if repair && !busy { return "重新配对本机" }
        if let t = model.supportStep.title { return L(t) }
        if model.phase == .stopping { return model.status.isEmpty ? "正在收尾" : "正在检查控制通道" }
        if model.phase != .idle { return "正在检查控制通道" }
        if !device.paired { return device.title.isEmpty ? "用语音操控你的 iPhone" : L(device.title) }
        if verified { return "控制通道已就绪" }
        return "检查本机控制"
    }
    private var subtitle: String {
        if device.pairing || device.busy { return L(device.info) }
        if let fault { return L(fault.message) }
        if repair && !busy {
            return "iOS 不再信任已保存的配对，请在 Wi-Fi 下重新配对。你的火山引擎密钥不受影响。"
        }
        if offer { return "需要下载一份小文件以启用点击、滑动、中文输入和切换 App 能力。" }
        if busy { return model.status.isEmpty ? "请保持 Mobile Dive 处于前台。" : L(model.status) }
        if !device.paired {
            return device.info.isEmpty
                ? "连接可信 Wi-Fi 并配对本机后，豆包即可帮你打开 App、点击、滑动和输入中文。"
                : L(device.info)
        }
        if complete {
            return "可以先测试一次点击，或完成设置开始语音操控。"
        }
        if verified {
            return "本机控制已验证通过，请配置火山引擎密钥以启用豆包全链路。"
        }
        return "已完成配对，接下来验证系统能否正常接收点击和切换 App。"
    }
    private var note: String {
        if busy || fault != nil { return "" }
        if repair { return "请在系统“设置 → 隐私与安全性 → 开发者模式”中选择 Mobile Dive 完成信任。" }
        let files = "首次初始化可能需要下载约 20.5 MB 组件并向 Apple 验证签名。"
        if !device.paired { return "配对信息仅保存在本机。" + files }
        if offer { return "组件约 20.5 MB，下载时会向 Apple 请求签名授权。" }
        if verified && !model.signedIn { return "密钥仅保存在本机，直连你的火山引擎账号。" }
        if complete { return "每次开始通话前都需要你手动允许麦克风与屏幕共享。" }
        return "检查时会启用临时本地 VPN，可能会短暂断开你的其他 VPN。" + files
    }
    var body: some View {
        GeometryReader { bounds in
            let tight = bounds.size.height < 660 || type.isAccessibilitySize
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        FlightCloud(
                            symbol: error ? "exclamationmark" : verified ? "checkmark" : nil,
                            moving: busy, paused: showingDetails || scene != .active
                        )
                        .frame(height: error ? (tight ? 72 : 104) : tight ? 116 : (device.pairing ? 148 : min(190, bounds.size.height * 0.29)))
                        .padding(.bottom, error ? 16 : tight ? 22 : 38)
                        if !model.supportStep.busy {
                            SetupSteps(step: step, finished: complete)
                        }
                        Text(title).font(.system(.title, design: .default, weight: .bold))
                            .tracking(-0.8).multilineTextAlignment(.center)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader).padding(.top, 20)
                            .padding(.horizontal, 18)
                        if let progress = model.supportStep.progress {
                            let value = model.checked ? 1 : progress
                            ProgressView(value: value)
                                .progressViewStyle(SetupTrack())
                                .accessibilityLabel("配置进度")
                                .accessibilityIdentifier("flight.preparation.progress")
                                .frame(maxWidth: 230).padding(.horizontal, 28).padding(.top, 24)
                                .animation(reduced ? nil : .easeOut(duration: 0.23), value: value)
                        } else {
                            Text(subtitle).font(.body).foregroundStyle(FlightPalette.detail)
                                .lineSpacing(3).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 30).padding(.top, 12)
                            if let fault {
                                FaultSteps(fault: fault).padding(.horizontal, 22).padding(.top, 20)
                            }
                            if device.pairing {
                                Text("如果系统提示重启，解锁后请确认开启开发者模式，再重新配对。")
                                    .foregroundStyle(FlightPalette.detail).font(.subheadline).padding(.horizontal, 32)
                                    .padding(.top, 18)
                            } else if busy {
                                ProgressView().tint(FlightPalette.action).padding(.top, 20)
                            }
                        }
                        if type.isAccessibilitySize { footer.padding(.top, 16) }
                    }
                    .padding(.vertical, 12).frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.center, for: .alignment).scrollBounceBehavior(.basedOnSize)
                .id(step.description + title)
                VStack(spacing: 12) {
                    Group { if let fault {
                        HStack(spacing: 28) {
                            FaultDetailsButton(fault: fault, report: report)
                            if fault.fix == .appSettings {
                                Button("重试") { device.paired ? check() : device.pair() }
                                    .accessibilityIdentifier("flight.recheck")
                            } else if device.paired && fault.fix != .retry && fault.fix != .prepare {
                                Button("重新检查", action: check)
                                    .accessibilityIdentifier("flight.recheck")
                            }
                        }
                    } else if repair && !busy {
                        Button("重新检查", action: check)
                            .accessibilityIdentifier("flight.recheck")
                    } else if complete {
                        Button("单次点击测试", action: test).accessibilityIdentifier("flight.guide.tap")
                    } else if offer {
                        Button("安装说明") { showingDetails = true }
                            .accessibilityIdentifier("flight.details")
                    } }.buttonStyle(FlightTextButton())
                    mainButton
                    if !type.isAccessibilitySize { footer }
                }
                .frame(maxWidth: 370).padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 16)
            }
            .animation(reduced ? nil : .easeInOut(duration: 0.36), value: step)
            .animation(reduced ? nil : .easeInOut(duration: 0.25), value: offer)
        }
        .multilineTextAlignment(.center)
        .sheet(
            isPresented: $showingDetails,
            onDismiss: {
                defer { recheck = false }
                if recheck && offer && scene == .active { model.checkConnection() }
            }
        ) {
            FlightPage(title: "安装说明", id: "flight.details.done", close: { showingDetails = false }) {
                FlightSection {
                    info("这是什么", "iphone", .sky,
                        "Apple 开发者磁盘镜像为本机提供受信任的触控与界面控制服务。")
                    info("文件来源", "arrow.down", .mint,
                        "Mobile Dive 通过 Wi-Fi 下载约 20.5 MB 组件并校验完整性，下载完成前不会断开你自己的 VPN。")
                    info("签名验证", "lock.shield.fill", .lilac,
                        "安装时仅向 Apple 签名服务器校验设备标识，不上传屏幕或麦克风数据。")
                }
                Button("重新检查") {
                    recheck = true
                    showingDetails = false
                }
                .buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.recheck")
            }
            .presentationDetents(type.isAccessibilitySize ? [.large] : [.fraction(0.62), .large])
        }
    }

    @ViewBuilder private var footer: some View {
        if !note.isEmpty {
            Text(note).font(.footnote).foregroundStyle(FlightPalette.detail)
                .lineSpacing(2).padding(.horizontal, 10).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func info(_ title: LocalizedStringKey, _ icon: String, _ hue: FlightHue, _ copy: LocalizedStringKey) -> some View {
        FlightRow(title: title, note: copy, icon: icon, hue: hue).padding(.vertical, 3)
    }
    @ViewBuilder private var mainButton: some View {
        if busy {
            if model.supportStep == .installing || model.phase == .stopping {
                Color.clear.frame(height: 60).accessibilityHidden(true)
            } else {
                button("取消", "stop", secondary: true) {
                    if device.pairing || device.busy {
                        device.stop()
                    } else {
                        model.stop()
                    }
                }
            }
        } else if let fault, fault.fix != .none {
            switch fault.fix {
            case .pair: button("重新配对", "repair", action: device.pair)
            case .appSettings: button("打开系统设置", "settings.open", action: AppSettings.open)
            case .signIn: button("配置火山引擎", "connect", action: configure)
            case .prepare where model.supportStep == .offer:
                button("重试", "prepare", action: model.prepareControls)
            default:
                if device.paired { button("重试", "verify", action: check) }
                else { button("配对本机", "pair", action: device.pair) }
            }
        } else if repair {
            button("重新配对", "repair", action: device.pair)
        } else if !device.paired {
            button("配对本机", "pair", action: device.pair)
        } else if offer {
            button("下载并安装", "prepare", action: model.prepareControls)
        } else if !verified {
            button("检查连接", "verify", action: check)
        } else if !model.signedIn {
            button("配置火山引擎", "connect", action: configure)
        } else {
            button("完成设置", "finish", action: finish)
        }
    }
    private func check() {
        device.repairSuggested = false
        device.dismissFault()
        model.checkConnection()
    }
    private func button(_ label: String, _ id: String, secondary: Bool = false, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(label).font(.headline)
                if !secondary { Image(systemName: "arrow.right").font(.callout.bold()).accessibilityHidden(true) }
            }
        }.buttonStyle(FlightButton(secondary ? .quiet : .primary))
            .accessibilityIdentifier("flight." + id)
    }
}

private struct SetupSteps: View {
    let step: Int
    let finished: Bool
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(["配对", "检查", "配置"].enumerated()), id: \.element) { index, name in
                let done = finished || index + 1 < step, now = !finished && index + 1 == step
                if index > 0 {
                    Capsule().fill(FlightPalette.ink.opacity(done || now ? 0.35 : 0.12)).frame(width: 16, height: 2)
                }
                HStack(spacing: 6) {
                    ZStack {
                        Circle().fill(now ? FlightPalette.ink : done ? FlightPalette.sea : FlightPalette.ink.opacity(0.09))
                        if done { Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white) }
                        else { Text("\(index + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(now ? .white : FlightPalette.detail) }
                    }
                    .frame(width: 22, height: 22)
                    if !type.isAccessibilitySize {
                        Text(name).font(.footnote.weight(.semibold)).foregroundStyle(now ? FlightPalette.ink : FlightPalette.detail)
                            .fixedSize()
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityElement(children: .ignore).accessibilityLabel(finished ? "配置完成" : "第 \(step) 步，共 3 步")
    }
}

private struct SetupTrack: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        let fraction = configuration.fractionCompleted ?? 0
        Capsule().fill(FlightPalette.ink.opacity(0.09))
            .overlay(alignment: .leading) {
                GeometryReader { track in
                    Capsule().fill(
                        LinearGradient(
                            colors: [FlightPalette.action, Color(red: 0.09, green: 0.71, blue: 0.82)],
                            startPoint: .leading, endPoint: .trailing)
                    )
                    .frame(width: track.size.width * fraction)
                }
            }
            .frame(height: 7)
    }
}
