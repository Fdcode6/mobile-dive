import SwiftUI

struct Suggestion: Identifiable {
    let words: String
    let icon: String
    let hue: FlightHue
    var id: String { words }
    static let all = [
        Suggestion(words: "Play a cooking video on YouTube", icon: "play.fill", hue: .rose),
        Suggestion(words: "Text Sam that I’m ten minutes late", icon: "message.fill", hue: .mint),
        Suggestion(words: "Find a coffee shop open near me", icon: "map.fill", hue: .sky),
        Suggestion(words: "Multiply 47 by 29 in Calculator", icon: "plus.forwardslash.minus", hue: .lilac),
    ]
}

/// One idea at a time on the home screen, for anyone unsure what to ask.
struct SuggestionTicker: View {
    let paused: Bool
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let idea = Suggestion.all[index % Suggestion.all.count]
        // Plain words. Anything with a shape around it here looks tappable.
        Text("“\(idea.words)”").font(.body.italic()).foregroundStyle(FlightPalette.detail.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
            .id(idea.id).transition(reduced ? .identity : .opacity)
            .accessibilityLabel("For example: \(idea.words)")
        .task(id: paused || reduced) {
            guard !paused, !reduced else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                withAnimation(.smooth(duration: 0.45)) { index += 1 }
            }
        }
    }
}

struct HelpPage: View {
    let close: () -> Void
    var body: some View {
        FlightPage(title: "How it works", close: close) {
            FlightSection(title: "A call in three steps") {
                HelpStep(number: 1, title: "Start", words: "Tap Start Skydive, turn on the microphone and share your entire screen.")
                HelpStep(number: 2, title: "Talk", words: "When the Home Screen appears, say what you want. Skydive opens apps, taps and types while you watch.")
                HelpStep(number: 3, title: "Answer or stop", words: "If Skydive asks you something, speak, reply to its notification or come back here. To end the call, tap the sharing indicator at the top of the screen or Stop Skydive.")
            }
            FlightSection(title: "Try saying") {
                ForEach(Suggestion.all) { idea in
                    FlightRow(title: "“\(idea.words)”", icon: idea.icon, hue: idea.hue)
                }
            }
            FlightSection(title: "Good to know") {
                HelpTopic(title: "What OpenAI receives", icon: "eye.fill", hue: .lilac,
                    words: "Your entire screen and your voice during a call, including app switches and notifications. Skydive can also control this iPhone until the call ends. Keep sensitive information offscreen.")
                HelpTopic(title: "Pairing", icon: "link", hue: .sky,
                    words: "On trusted Wi-Fi, tap Pair this iPhone and allow Local Network. In Settings → Privacy & Security → Developer Mode, select Mobile Dive. If Developer Mode isn’t listed, wait 10 seconds while Mobile Dive is pairing and reopen Settings. If you need to turn it on, restart, confirm after unlocking and pair again.")
                HelpTopic(title: "The one-time download", icon: "arrow.down", hue: .mint,
                    words: "If iOS needs Apple’s control files, Mobile Dive downloads 20.5 MB and installs them. Keep the app open until it finishes.")
                HelpTopic(title: "Signing in", icon: "person.fill", hue: .rose,
                    words: "Tap Connect ChatGPT once the controls are verified. Safari may show Codex, because this independent app uses an experimental sign-in.")
                HelpTopic(title: "Your own VPN", icon: "lock.shield.fill", hue: .lilac,
                    words: "iOS runs one VPN at a time, so Mobile Dive Local replaces yours during a call. Reconnect yours afterward if needed. If your VPN app can return 10.7.0.1 to this iPhone, Mobile Dive uses it instead and leaves it connected. Clash, sing-box and Surge support this. Fix a problem has the setting.")
                HelpTopic(title: "Cellular data", icon: "cellularbars", hue: .sky,
                    words: "iOS opens controls on Wi-Fi or in Airplane Mode, not on cellular alone. When asked, turn on Airplane Mode for a moment, then turn it off again. The call keeps working on cellular.")
            }
            FlightSection(footer: "Every problem shows a code such as MD-31. Tap Details for steps and a report you can share.") {
                Link(destination: FlightFault.guide) {
                    FlightRow(title: "Fix a problem", note: "Open the troubleshooting guide", icon: "wrench.and.screwdriver.fill", hue: .mint) {
                        RowArrow(leaves: true)
                    }
                }
                .buttonStyle(RowButton())
            }
        }
    }
}

private struct HelpStep: View {
    let number: Int
    let title: LocalizedStringKey
    let words: LocalizedStringKey
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(FlightPalette.ink, in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(words).font(.subheadline).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 15).padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

private struct HelpTopic: View {
    let title: LocalizedStringKey
    let icon: String
    let hue: FlightHue
    let words: LocalizedStringKey
    var body: some View {
        DisclosureGroup { Text(words) } label: { FlightRow(title: title, icon: icon, hue: hue) }
            .disclosureGroupStyle(FlightDisclosure())
    }
}

/// Skydive's last answer, in full.
struct AnswerPage: View {
    let answer: String
    let close: () -> Void
    @State private var copied = false
    var body: some View {
        FlightPage(title: "Answer", close: close) {
            Text(verbatim: answer).font(.title3).lineSpacing(5).textSelection(.enabled).privacySensitive()
                .frame(maxWidth: .infinity, alignment: .leading).padding(20).flightCard()
        } bottom: {
            HStack(spacing: 12) {
                Button {
                    UIPasteboard.general.string = answer
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(FlightButton())
                ShareLink(item: answer) { Label("Share", systemImage: "square.and.arrow.up") }
                    .buttonStyle(FlightButton(.quiet))
            }
            .padding(.horizontal, 18).padding(.vertical, 10)
        }
    }
}
