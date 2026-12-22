import SwiftUI

/// The shared pieces of every page: one card, one row, one layout.
extension View {
    func flightCard(radius: CGFloat = 26) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(.white.opacity(0.82), in: shape)
            .overlay(shape.stroke(.white, lineWidth: 1))
            .shadow(color: FlightPalette.ink.opacity(0.05), radius: 14, y: 6)
    }
}

/// A sheet with the app's own sky, a title and a way out.
struct FlightPage<Content: View, Bottom: View>: View {
    let title: LocalizedStringKey
    var id = "flight.done"
    let close: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let bottom: Bottom

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content }
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                    .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(PageBottom(bar: bottom))
            .background { FlightSky(calm: true) }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "xmark", action: close).accessibilityIdentifier(id)
                }
            }
        }
        .foregroundStyle(FlightPalette.ink).tint(FlightPalette.ink)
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
    init(title: LocalizedStringKey, id: String = "flight.done", close: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, id: id, close: close, content: content) { EmptyView() }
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
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .flightCard()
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
        case .mint: [Color(red: 0.76, green: 0.99, blue: 0.93), Color(red: 0.56, green: 0.93, blue: 0.93)]
        case .sky: [Color(red: 0.78, green: 0.94, blue: 1), Color(red: 0.60, green: 0.80, blue: 1)]
        case .lilac: [Color(red: 0.89, green: 0.87, blue: 1), Color(red: 0.74, green: 0.73, blue: 1)]
        case .rose: [Color(red: 1, green: 0.90, blue: 0.97), Color(red: 0.98, green: 0.76, blue: 0.93)]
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
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(FlightPalette.ink)
                .frame(width: 34, height: 34)
                .background(
                    LinearGradient(colors: hue.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
