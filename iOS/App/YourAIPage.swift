import SwiftUI

/// Who runs the phone, and the choices that change how. Everything applies from
/// the next call.
struct YourAIPage: View {
    let brain: Brain
    let use: (Brain) -> Void
    let close: () -> Void
    @State private var setup = RouterSetup.saved
    @State private var doubao = RouterSetup.doubaoSaved

    var body: some View {
        FlightPage(title: "Your AI", id: "ai.done", close: close) {
            VStack(spacing: 10) {
                Choice(title: "豆包（火山引擎）", note: "\(doubao.fast ? "专属极速通道" : "常规标准档") + 流式 ASR 2.0 + Vivi 2.0", chosen: brain == .doubao, id: "ai.doubao") { use(.doubao) }
                Choice(title: "Skydive", note: "On your ChatGPT plan", chosen: brain == .skydive, id: "ai.skydive") { use(.skydive) }
                Choice(title: "Your own mix", note: "On OpenRouter. Experimental", chosen: brain == .mix, id: "ai.mix") { use(.mix) }
            }
            if brain == .doubao { DoubaoSections(setup: $doubao) }
            else if brain == .mix { MixSections(setup: $setup) }
            else { Text("OpenAI hears you and sees your screen.").modifier(SmallPrint()) }
        }
        .onChange(of: setup) { _, next in RouterSetup.saved = next }
        .onChange(of: doubao) { _, next in RouterSetup.doubaoSaved = next }
    }
}
struct SmallPrint: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            .padding(.horizontal, 16).fixedSize(horizontal: false, vertical: true)
    }
}

private struct Choice: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let chosen: Bool
    let id: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(note).font(.footnote).foregroundStyle(FlightPalette.detail)
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(chosen ? FlightPalette.sea : FlightPalette.detail.opacity(0.4))
            }
            .padding(.horizontal, 18).padding(.vertical, 14).contentShape(Rectangle())
            .flightCard()
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(FlightPalette.sea.opacity(chosen ? 0.6 : 0), lineWidth: 1.5))
        }
        .buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : []).accessibilityIdentifier(id)
    }
}

private struct DoubaoSections: View {
    @Binding var setup: RouterSetup
    var body: some View {
        FlightSection(title: "推理通道", footer: "高速仅调用 mobile-dive 专属接入点，不影响账号内其他项目；单价约为标准档 2 倍，触发限流自动降级回标准档。", inset: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("推理通道", selection: $setup.fast) {
                    Text("高速 (Fast)").tag(true)
                    Text("常规标准").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("ai.doubao.tier")
                Text(setup.fast
                     ? (setup.hands.supportsDoubaoFast
                        ? "当前使用专属极速接入点：\(RouterModel.doubaoFastEndpoints[setup.hands.id] ?? "")"
                        : "当前所选模型暂未配置专属极速接入点，将自动回退标准档。")
                     : "当前显式使用标准档（service_tier: default），更省费用。")
                    .font(.footnote)
                    .foregroundStyle(FlightPalette.detail)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        FlightSection(title: "选择豆包视觉模型", footer: "LTS = 长期稳定版；GUI = 专门优化了找按钮与点击坐标；前 3 个已开通专属高速接入点。", inset: 18) {
            ForEach(Self.orderedModels) { model in
                Pick(title: "\(model.name)", note: "\(Self.note(for: model, fast: setup.fast))",
                     badge: model.id == Self.recommendedID ? "推荐" : nil,
                     chosen: model.id == setup.hands.id) { setup.hands = model }
            }
        }
        FlightSection(title: "语音链路") {
            FlightRow(title: "语音识别", note: "豆包流式 ASR 2.0（volc.seedasr.sauc.duration）", icon: "ear.fill", hue: .rose)
            FlightRow(title: "语音播报", note: "seed-tts-2.0 · Vivi 2.0", icon: "speaker.wave.2.fill", hue: .mint)
        }
    }

    private static let recommendedID = "doubao-seed-2-0-lite-260428"
    private static var orderedModels: [RouterModel] {
        RouterModel.doubaoTested.sorted { ($0.id == recommendedID ? 0 : 1) < ($1.id == recommendedID ? 0 : 1) }
    }

    private static func note(for model: RouterModel, fast: Bool) -> String {
        switch model.id {
        case "doubao-seed-2-0-lite-260428":
            return "\(fast ? "高速约 1.1s" : "标准约 2.5s") · 默认推荐 · GUI 操控专精，复杂 App 更准"
        case "doubao-seed-2-1-lite-260915":
            return "\(fast ? "高速约 1.0s" : "标准约 1.7s") · 综合均衡 · 速度与理解不错"
        case "doubao-seed-2-0-mini-260428":
            return "\(fast ? "高速约 1.1s" : "标准约 1.1s") · 最省钱 · 长期稳定，适合简单跳转"
        case "doubao-seed-2-2-turbo-261215":
            return "仅标准档 · 规划理解强，但暂不支持高速且稍贵"
        case "doubao-seed-2-1-turbo-260628":
            return "仅标准档 · 高配界面操控，费用较高"
        default:
            return model.id
        }
    }
}

private struct MixSections: View {
    @Binding var setup: RouterSetup
    @State private var credit: Double?
    @State private var last = RouterTally.last

    var body: some View {
        FlightSection(footer: footer) { Tradeoff(setup: $setup).padding(18) }
        FlightSection {
            NavigationLink { HandsPage(hands: $setup.hands) } label: {
                FlightRow(title: "Sees and taps", note: "\(setup.hands.name)", icon: "hand.tap.fill", hue: .sky) { RowArrow() }
            }
            .buttonStyle(RowButton()).accessibilityIdentifier("ai.hands")
            NavigationLink { EarsPage(ears: $setup.ears) } label: {
                FlightRow(title: "Hears you", note: "\(setup.ears.name)", icon: "ear.fill", hue: .rose) { RowArrow() }
            }
            .buttonStyle(RowButton()).accessibilityIdentifier("ai.ears")
            NavigationLink { AdvancedPage(setup: $setup) } label: {
                FlightRow(title: "Advanced", note: setup.changes == 0 ? nil : "\(setup.changes) changed",
                    icon: "slider.horizontal.3", hue: .lilac) { RowArrow() }
            }
            .buttonStyle(RowButton()).accessibilityIdentifier("ai.advanced")
        }
        FlightSection(footer: "ElevenLabs hears you. \(setup.hands.maker) sees your screen.") {
            if let last {
                FlightRow(title: "Last call", note: "\(words(last))", icon: "clock.fill", hue: .lilac)
            }
            Link(destination: URL(string: "https://openrouter.ai/activity")!) {
                FlightRow(title: "OpenRouter credit", icon: "creditcard.fill", hue: .mint) {
                    HStack(spacing: 6) {
                        if let credit { Text(credit, format: .currency(code: "USD")).font(.subheadline.weight(.semibold)).monospacedDigit() }
                        RowArrow(leaves: true)
                    }
                }
            }
            .buttonStyle(RowButton())
        }
        .task { credit = await RouterCatalog.credit() }
    }
    private var footer: LocalizedStringKey? {
        if setup.hands.passed == nil { return "Not tested by us." }
        return setup.tuning.changes > 0 ? "Tested without your own settings." : nil
    }
    /// What the choices above did for its owner, in numbers only.
    private func words(_ tally: RouterTally) -> String {
        ["\(tally.requests) \(tally.requests == 1 ? "request" : "requests")", tally.each.map { ModelPrice.seconds($0) + " a step" }, ModelPrice.words(tally.dollars * 100)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// The three tested places between fast and careful, and what each one means.
private struct Tradeoff: View {
    @Binding var setup: RouterSetup
    private var place: Binding<Double> {
        Binding(get: { Double((setup.preset ?? .balanced).rawValue) }, set: { value in
            guard let preset = RouterSetup.Preset(rawValue: Int(value.rounded())), preset != setup.preset else { return }
            setup.hands = preset.model
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title3.weight(.bold)).tracking(-0.4)
            VStack(spacing: 6) {
                Slider(value: place, in: 0...2, step: 1) { Text("Speed or accuracy") } minimumValueLabel: {
                    Image(systemName: "hare.fill")
                } maximumValueLabel: {
                    Image(systemName: "scope")
                }
                .tint(FlightPalette.sea).opacity(setup.preset == nil ? 0.45 : 1).accessibilityIdentifier("ai.tradeoff")
                .accessibilityValue(Text(title))
                HStack { Text("Faster"); Spacer(); Text("More accurate") }.font(.caption).foregroundStyle(FlightPalette.detail)
            }
            if setup.hands.passed != nil {
                HStack(alignment: .top, spacing: 10) {
                    Fact(value: setup.hands.pace.map(ModelPrice.seconds), label: "a step")
                    Fact(value: setup.hands.passed.map { "\($0) of \(RouterModel.trials)" }, label: "tests passed")
                    Fact(value: setup.hands.each.map(ModelPrice.words), label: "a request")
                }
            }
        }
    }
    private var title: LocalizedStringKey {
        switch setup.preset {
        case .fastest: "Fastest"
        case .balanced: "Balanced"
        case .careful: "Most careful"
        case nil: "Your own pick"
        }
    }
}
private struct Fact: View {
    let value: String?
    let label: LocalizedStringKey
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "–").font(.headline).monospacedDigit().contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(FlightPalette.detail).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}
enum ModelPrice {
    static func words(_ cents: Double) -> String {
        cents < 1 ? "under 1¢" : cents < 100 ? "\(Int(cents.rounded()))¢" : (cents / 100).formatted(.currency(code: "USD"))
    }
    static func seconds(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) s" }
}
private extension RouterModel {
    var each: Double? { cents.map { $0 / 10 } }
}

private struct EarsPage: View {
    @Binding var ears: RouterSetup.Ears
    var body: some View {
        ChoicePage(title: "Hears you") {
            FlightSection(footer: "Both understand many languages.", inset: 18) {
                ForEach(RouterSetup.Ears.allCases) { option in
                    Pick(title: "\(option.name)", note: option.foresees ? "Can tell when you’re about to finish" : "Waits until you’ve finished",
                        chosen: option == ears) { ears = option }
                }
            }
        }
    }
}

private struct HandsPage: View {
    @Binding var hands: RouterModel
    @State private var others = [RouterModel]()
    @State private var failed = false
    @State private var query = ""
    private var found: [RouterModel] {
        let words = query.trimmingCharacters(in: .whitespaces)
        let known = Set(RouterModel.tested.map(\.id))
        return others.filter { !known.contains($0.id) && (words.isEmpty || $0.name.localizedStandardContains(words) || $0.maker.localizedStandardContains(words)) }
    }
    var body: some View {
        ChoicePage(title: "Sees and taps") {
            if query.isEmpty {
                FlightSection(title: "Tested on an iPhone screen", footer: "Time a step, tests passed, cost a request.", inset: 18) {
                    ForEach(RouterModel.tested) { model in row(model) }
                }
            }
            if !RouterModel.tested.contains(where: { $0.id == hands.id }), query.isEmpty {
                FlightSection(title: "Your pick", inset: 18) { row(hands) }
            }
            FlightSection(title: "Everything else on OpenRouter", footer: "Not tested by us. Some will miss.", inset: 18) {
                if found.isEmpty {
                    Text(failed ? "Couldn’t load the list. Check your connection." : others.isEmpty ? "Loading…" : "No match.")
                        .font(.subheadline).foregroundStyle(FlightPalette.detail).padding(18).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(found.prefix(query.isEmpty ? 12 : 40)) { model in row(model) }
                }
            }
        }
        .searchable(text: $query, prompt: "Search models")
        .task {
            guard others.isEmpty else { return }
            do { others = try await RouterCatalog.models(); failed = others.isEmpty } catch { failed = true }
        }
    }
    private func row(_ model: RouterModel) -> some View {
        Pick(title: "\(model.name)", note: "\(facts(model))", chosen: model.id == hands.id) { hands = model }
    }
    private func facts(_ model: RouterModel) -> String {
        [model.maker, model.pace.map(ModelPrice.seconds), model.passed.map { "\($0) of \(RouterModel.trials)" },
         model.each.map { (model.pace == nil && $0 >= 1 ? "about " : "") + ModelPrice.words($0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// A second level inside the sheet, with the same sky and cards.
struct ChoicePage<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .frame(maxWidth: 560).frame(maxWidth: .infinity)
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 28)
        }
        .background { FlightSky(calm: true) }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}
private struct Pick: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    var badge: LocalizedStringKey? = nil
    let chosen: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).font(.body.weight(.medium))
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(FlightPalette.sea, in: Capsule())
                        }
                    }
                    Text(note).font(.footnote).foregroundStyle(FlightPalette.detail)
                }
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if chosen { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(FlightPalette.sea) }
            }
            .padding(.horizontal, 18).padding(.vertical, 13).contentShape(Rectangle())
        }
        .buttonStyle(RowButton()).accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
