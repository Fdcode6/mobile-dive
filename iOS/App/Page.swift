import SwiftUI

/// The shared pieces of every page: one card, one row, one layout.
extension View {
    func flightCard(radius: CGFloat = 18) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(FlightPalette.card, in: shape)
            .overlay(shape.stroke(FlightPalette.border.opacity(0.65), lineWidth: 0.75))
    }
}

/// 统一子页容器：既支持作为独立 `.sheet`（自带 NavigationStack 与关闭按钮），也支持 `embedded = true` 直接 push 进主 NavigationStack（在 iPhone Duo 折叠屏自动获得右侧液态玻璃返回圆钮）。
struct FlightPage<Content: View, Bottom: View>: View {
    let title: LocalizedStringKey
    var id = "flight.done"
    var embedded = false
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom

    private var inner: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .modifier(PageBottom(bar: bottom))
        .background { FlightSky(calm: true, grouped: true) }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }

    var body: some View {
        Group {
            if embedded {
                inner
            } else {
                NavigationStack {
                    inner
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done", systemImage: "xmark", action: close).accessibilityIdentifier(id)
                            }
                        }
                }
            }
        }
        .foregroundStyle(FlightPalette.ink).tint(FlightPalette.action)
        .multilineTextAlignment(.leading)
        .presentationDragIndicator(.visible)
    }
}
/// An empty inset still counts as a tall one, and the page then
/// scrolls away past its own end. So a page without buttons gets no inset.
private struct PageBottom<Bar: View>: ViewModifier {
    let bar: Bar
    func body(content: Content) -> some View {
        if Bar.self == EmptyView.self { content } else { content.safeAreaInset(edge: .bottom) { bar } }
    }
}
extension FlightPage where Bottom == EmptyView {
    init(title: LocalizedStringKey, id: String = "flight.done", embedded: Bool = false, close: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, id: id, embedded: embedded, close: close, content: content) { EmptyView() }
    }
}

/// Related rows on one card, with what they're for above and what to know below.
struct FlightSection<Content: View>: View {
    var title: LocalizedStringKey?
    var footer: LocalizedStringKey?
    /// Where the lines between rows begin: past the icon, or at the text.
    var inset: CGFloat = 64
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let title {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(FlightPalette.detail)
                    .padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Rectangle().fill(FlightPalette.ink.opacity(0.07)).frame(height: 1).padding(.leading, inset)
                        }
                        row
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .flightCard(radius: 18)
            if let footer {
                Text(footer).font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2)
                    .padding(.horizontal, 16).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The icon's own colors, so every row belongs to the same app.
enum FlightHue {
    case mint, sky, lilac, rose
    fileprivate var colors: [Color] {
        switch self {
        case .mint: [FlightPalette.seaSoft, FlightPalette.seaSoft]
        case .sky: [FlightPalette.actionSoft, FlightPalette.actionSoft]
        case .lilac: [FlightPalette.lilacSoft, FlightPalette.lilacSoft]
        case .rose: [FlightPalette.dangerSoft, FlightPalette.dangerSoft]
        }
    }
    fileprivate var iconTint: Color {
        switch self {
        case .mint: FlightPalette.sea
        case .sky: FlightPalette.action
        case .lilac: FlightPalette.actionDeep
        case .rose: FlightPalette.danger
        }
    }
}

struct FlightRow<Trailing: View>: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    let icon: String
    let hue: FlightHue
    @ViewBuilder let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // Large text needs the width, so the status moves under the title.
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 10))
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(hue.iconTint)
                .frame(width: 34, height: 34)
                .background(hue.colors[0], in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    if let note {
                        Text(note).font(.footnote).foregroundStyle(FlightPalette.detail)
                    }
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 11).frame(minHeight: 58).contentShape(Rectangle())
    }
}
extension FlightRow where Trailing == EmptyView {
    init(title: LocalizedStringKey, note: LocalizedStringKey? = nil, icon: String, hue: FlightHue) {
        self.init(title: title, note: note, icon: icon, hue: hue) { EmptyView() }
    }
}

/// Where a row leads: on inside the app, or out to Settings or the web.
struct RowArrow: View {
    var leaves = false
    var body: some View {
        Image(systemName: leaves ? "arrow.up.right" : "chevron.right").font(.footnote.weight(.semibold))
            .foregroundStyle(FlightPalette.detail.opacity(0.6)).accessibilityHidden(true)
    }
}

struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(FlightPalette.ink.opacity(configuration.isPressed ? 0.06 : 0))
    }
}

/// A question that opens to its answer.
struct FlightDisclosure: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduced ? nil : .smooth(duration: 0.25)) { configuration.isExpanded.toggle() }
            } label: {
                configuration.label.overlay(alignment: .trailing) {
                    Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                        .foregroundStyle(FlightPalette.detail.opacity(0.6))
                        .rotationEffect(.degrees(configuration.isExpanded ? 180 : 0)).padding(.trailing, 16)
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(RowButton())
            .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
            if configuration.isExpanded {
                configuration.content.font(.callout).foregroundStyle(FlightPalette.detail).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 63).padding(.trailing, 18).padding(.bottom, 16)
            }
        }
    }
}
