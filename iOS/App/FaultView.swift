import SwiftUI
import UIKit

/// The numbered steps for one failure.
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
                    .accessibilityLabel("Step \(index + 1). \(step)")
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 17)
            .background(.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white, lineWidth: 1))
            .frame(maxWidth: 380)
            .accessibilityIdentifier("flight.fault.steps")
        }
    }
}

/// Opens the report. The code stays visible so it can be read out or searched.
struct FaultDetailsButton: View {
    let fault: FlightFault
    let report: String
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                Text("Details")
                Text(fault.label).font(.footnote.weight(.semibold).monospaced())
                    .foregroundStyle(FlightPalette.detail)
            }
            .font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Details, code \(fault.label)")
        .accessibilityIdentifier("flight.fault.details")
        .sheet(isPresented: $showing) { FaultSheet(fault: fault, report: report) }
    }
}

struct FaultSheet: View {
    let fault: FlightFault
    let report: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    private var sending: some View {
        HStack(spacing: 12) {
            Button {
                UIPasteboard.general.string = report
                copied = true
            } label: {
                let symbol = copied ? "checkmark" : "doc.on.doc"
                ViewThatFits(in: .horizontal) {
                    Label(copied ? "Copied" : "Copy report", systemImage: symbol)
                    Label(copied ? "Copied" : "Copy", systemImage: symbol)
                }
                .lineLimit(1).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel(copied ? "Copied" : "Copy report")
            .accessibilityIdentifier("flight.fault.copy")
            ShareLink(item: report) {
                Label("Share", systemImage: "square.and.arrow.up").lineLimit(1).frame(maxWidth: .infinity, minHeight: 30)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("flight.fault.share")
        }
        .font(.body.weight(.semibold)).buttonBorderShape(.capsule).controlSize(.large)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .background(FlightPalette.sheet.ignoresSafeArea())
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(fault.title).font(.title2.weight(.bold)).tracking(-0.5)
                            .accessibilityAddTraits(.isHeader)
                        Text(fault.message).font(.body).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                    }
                    Link(destination: fault.link) {
                        Label("Open the guide for \(fault.label)", systemImage: "book")
                            .font(.body.weight(.medium)).frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("flight.fault.guide")
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Report").font(.headline)
                        ScrollView(.horizontal) {
                            Text(verbatim: report).font(.caption.monospaced()).foregroundStyle(FlightPalette.ink)
                                .lineSpacing(3).textSelection(.enabled).padding(14)
                                .accessibilityIdentifier("flight.fault.report")
                        }
                        .scrollIndicators(.visible)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        Text("Setup steps, simple counts, screen sizes, iPhone model and iOS version only. No names, addresses, account details or screen contents. Nothing is sent unless you share it.")
                            .font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                    }
                }
                .padding(24).frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
            // Always in view, also on a short screen.
            .safeAreaInset(edge: .bottom) { sending }
            .foregroundStyle(FlightPalette.ink)
            .background(FlightPalette.sheet.ignoresSafeArea())
            .navigationTitle(fault.label).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("flight.fault.done")
                }
            }
        }
        .tint(FlightPalette.action)
        .presentationDetents([.large]).presentationDragIndicator(.visible)
    }
}

@MainActor enum AppSettings {
    static func open() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}
