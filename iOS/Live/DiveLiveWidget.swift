import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main struct DiveLiveWidgetBundle: WidgetBundle {
    var body: some Widget {
        DiveLiveActivityWidget()
        XiaobaiControlWidget()
    }
}

/// 控制中心 / 锁屏一键按钮：不离开当前 App，直接拉起或结束「小白助手」语音操控，并实时同步状态。
struct XiaobaiControlWidget: ControlWidget {
    struct Provider: ControlValueProvider {
        var previewValue: CallControl { .idle }
        func currentValue() async throws -> CallControl { .read() }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: CallControl.kind, provider: Provider()) { phase in
            ControlWidgetButton(action: DiveControlIntent(phase.action)) {
                switch phase {
                case .idle: Label("启动小白助手", systemImage: "mic.fill")
                case .starting: Label("取消启动", systemImage: "xmark.circle.fill")
                case .live: Label("停止小白助手", systemImage: "stop.circle.fill")
                case .stopping: Label("正在结束…", systemImage: "hourglass")
                }
            }
            .tint(phase == .stopping ? .orange : phase == .live ? .red : .blue)
        }
        .displayName("小白助手")
        .description("在任意 App 中通过控制中心一键启动或结束小白助手")
    }
}

struct DiveLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DiveActivityAttributes.self) { context in
            LockScreenDiveView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.88))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let accent = Self.tint(for: context.state.mode)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(accent)
                            .frame(width: 8, height: 8)
                        Text(context.state.detailState)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.startedAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.trailing)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Text("你：")
                                    .foregroundStyle(.white.opacity(0.55))
                                Text(context.state.heard)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            HStack(spacing: 4) {
                                Text("AI：")
                                    .foregroundStyle(.white.opacity(0.55))
                                Text(context.state.reply)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        .font(.caption)

                        HStack(spacing: 8) {
                            Button(intent: TogglePauseDiveIntent()) {
                                Label(
                                    context.state.mode == .paused ? "继续" : "暂停",
                                    systemImage: context.state.mode == .paused ? "play.fill" : "pause.fill"
                                )
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    context.state.mode == .paused ? Color.teal : Color.white.opacity(0.16),
                                    in: Capsule()
                                )
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)

                            Button(intent: StopDiveIntent()) {
                                Label("结束共享", systemImage: "stop.fill")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(Color.red.opacity(0.24), in: Capsule())
                                    .foregroundStyle(Color(red: 1, green: 0.48, blue: 0.52))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                    Text(context.state.compactLabel)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.leading, 2)
            } compactTrailing: {
                Text(context.state.mode == .paused ? "待机" : "小白")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .padding(.trailing, 2)
            } minimal: {
                Text(context.state.compactLabel)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .keylineTint(accent)
        }
    }

    static func tint(for mode: DiveActivityAttributes.ContentState.Mode) -> Color {
        switch mode {
        case .listening: Color(red: 0.02, green: 0.714, blue: 0.486)
        case .working: Color(red: 0.23, green: 0.51, blue: 0.96)
        case .paused: .orange
        }
    }

    static func symbol(for mode: DiveActivityAttributes.ContentState.Mode) -> String {
        switch mode {
        case .listening: "mic.fill"
        case .working: "sparkles"
        case .paused: "pause.fill"
        }
    }
}

private struct LockScreenDiveView: View {
    let context: ActivityViewContext<DiveActivityAttributes>

    var body: some View {
        let accent = DiveLiveActivityWidget.tint(for: context.state.mode)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 6) {
                    Circle().fill(accent).frame(width: 8, height: 8)
                    Text(context.state.detailState)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer()
                Text(context.attributes.startedAt, style: .timer)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("你：\(context.state.heard)")
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.head)
                Text("AI：\(context.state.reply)")
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.caption)

            HStack(spacing: 8) {
                Button(intent: TogglePauseDiveIntent()) {
                    Label(
                        context.state.mode == .paused ? "继续" : "暂停",
                        systemImage: context.state.mode == .paused ? "play.fill" : "pause.fill"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        context.state.mode == .paused ? Color.teal : Color.white.opacity(0.16),
                        in: Capsule()
                    )
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button(intent: StopDiveIntent()) {
                    Label("结束共享", systemImage: "stop.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.24), in: Capsule())
                        .foregroundStyle(Color(red: 1, green: 0.48, blue: 0.52))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
    }
}
