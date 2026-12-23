import SwiftUI
import UIKit

/// 故障排查步骤列表。
struct FaultSteps: View {
    let fault: FlightFault
    var body: some View {
        if !fault.steps.isEmpty {
            VStack(alignment: .leading, spacing: 13) {
                ForEach(Array(fault.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 11) {
                        Text("\(index + 1)")
                            .font(.footnote.weight(.bold).monospacedDigit())
                            .foregroundStyle(FlightPalette.action)
                            .frame(minWidth: 12, alignment: .trailing)
                            .accessibilityHidden(true)
                        Text(step).font(.subheadline).foregroundStyle(FlightPalette.ink)
                            .lineSpacing(2).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("第 \(index + 1) 步：\(step)")
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 17)
            .flightCard()
            .frame(maxWidth: 380)
            .accessibilityIdentifier("flight.fault.steps")
        }
    }
}

/// 查看诊断报告按钮。
struct FaultDetailsButton: View {
    let fault: FlightFault
    let report: String
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                Text("详情")
                Text(fault.label).font(.footnote.weight(.semibold).monospaced())
                    .foregroundStyle(FlightPalette.detail)
            }
        }
        .buttonStyle(FlightTextButton())
        .accessibilityLabel("详情，代码 \(fault.label)")
        .accessibilityIdentifier("flight.fault.details")
        .sheet(isPresented: $showing) { FaultSheet(fault: fault, report: report) }
    }
}

struct FaultSheet: View {
    let fault: FlightFault
    let report: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    var body: some View {
        FlightPage(title: "\(fault.label)", id: "flight.fault.done", close: { dismiss() }) {
            VStack(alignment: .leading, spacing: 6) {
                Text(fault.title).font(.title2.weight(.bold)).tracking(-0.6).accessibilityAddTraits(.isHeader)
                Text(fault.message).font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            }
            .padding(.horizontal, 6)
            FlightSection(title: "诊断报告",
                footer: "仅包含连接阶段、统计计数、音量、屏幕尺寸、机型与系统版本，不含密钥或屏幕内容，也不会自动上传。") {
                ScrollView(.horizontal) {
                    Text(verbatim: report).font(.caption.monospaced()).lineSpacing(3).textSelection(.enabled).padding(16)
                        .accessibilityIdentifier("flight.fault.report")
                }
                .scrollIndicators(.visible)
            }
        } bottom: {
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = report
                    copied = true
                } label: {
                    let symbol = copied ? "checkmark" : "doc.on.doc"
                    ViewThatFits(in: .horizontal) {
                        Label(copied ? "已复制" : "复制报告", systemImage: symbol)
                        Label(copied ? "已复制" : "复制", systemImage: symbol)
                    }
                    .lineLimit(1)
                }
                .buttonStyle(FlightButton())
                .accessibilityLabel(copied ? "已复制" : "复制报告").accessibilityIdentifier("flight.fault.copy")
                ShareLink(item: report) { Label("分享", systemImage: "square.and.arrow.up").lineLimit(1) }
                    .buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.fault.share")
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
        .presentationDetents([.large])
    }
}

@MainActor enum AppSettings {
    static func open() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
    static func notifications() {
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
    }
}
