import Foundation

enum RouterVault { static func read() -> String? { nil } }

/// What a model asks for, turned into gestures. No model, network or phone.
@main enum MoveChecks {
    static func main() {
        func read(_ name: String, _ json: String, _ size: (Double, Double) = (588, 1280)) -> PhoneMove { .read(name, json, size: size) }
        // Pixels of the picture become fractions of the screen, and nothing lands outside it.
        precondition(read("tap", #"{"target":"4","x":294,"y":640}"#) == .tap(0.5, 0.5))
        for bad in [#"{"x":600,"y":10}"#, #"{"x":-1,"y":10}"#, #"{"x":10}"#, "nonsense"] {
            guard case .refused = read("tap", bad) else { preconditionFailure(bad) }
        }
        precondition(read("tap", #"{"x":294,"y":640,"then":[{"target":"5","x":147,"y":320}]}"#) == .taps([CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.25, y: 0.25)]))
        guard case .refused = read("tap", #"{"x":294,"y":640,"then":[{"x":900,"y":320}]}"#) else { preconditionFailure() }
        // To see what is further down, the finger moves up.
        guard case .gestures(let down) = read("scroll", #"{"direction":"down","amount":"page"}"#), case .drag(_, let from, _, let to, _) = down[0], from > to else { preconditionFailure() }
        // Everything a model can ask for is a gesture the phone takes.
        for (name, json) in [("scroll", #"{"direction":"left","amount":"half"}"#), ("press", #"{"button":"back"}"#), ("press", #"{"button":"delete","times":3}"#),
                             ("open_app", #"{"name":"App Store"}"#), ("drag", #"{"from_x":10,"from_y":10,"to_x":500,"to_y":10}"#), ("scroll", #"{"direction":"up","amount":"page","y":1279}"#)] {
            guard case .gestures(let steps) = read(name, json) else { preconditionFailure(name) }
            precondition(steps.allSatisfy(FlightPolicy.supports), "\(name) \(json)")
        }
        // Long and curly text goes in pieces the keyboard has.
        guard case .gestures(let typed) = read("type_text", "{\"text\":\"\u{201C}Caf\u{E9}\u{201D} " + String(repeating: "a", count: 300) + "\",\"submit\":true}") else { preconditionFailure() }
        precondition(typed.count == 4 && typed.last == .enter && typed.allSatisfy(FlightPolicy.supports))
        guard case .refused = read("type_text", #"{"text":"日本"}"#) else { preconditionFailure() }
        // A model once ended a call because it was done.
        precondition(PhoneMove.farewell("goodbye", heard: "Okay, goodbye."))
        precondition(!PhoneMove.farewell("Open Calculator", heard: "Open Calculator and work out 47 times 36."))
        precondition(!PhoneMove.farewell("", heard: "Goodbye") && !PhoneMove.farewell("end the call", heard: "Open Maps"))
        // Only a whole sentence is done without a model.
        precondition(PhoneMove.instant("Open the Camera app, please.") == .open("camera") && PhoneMove.instant("Go home.") == .home)
        for longer in ["Open Calculator and work out 47 times 36.", "Open the last photo in my library", "Go home and rest", "Open"] { precondition(PhoneMove.instant(longer) == nil, longer) }
        // An app named first can open before the sentence ends.
        precondition(PhoneMove.opening("Open Notes and") == "notes" && PhoneMove.opening("In the Maps app, how long") == "maps")
        for early in ["Open Notes", "Open the last photo in my library and", "In a minute remind me", "What's in Maps, and"] { precondition(PhoneMove.opening(early) == nil, early) }
        // OpenRouter's list: only models that see and use tools, and how they count.
        let list = RouterCatalog.read(Data(#"{"data":[{"id":"openai/x","name":"OpenAI: X","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]},"supported_parameters":["tools"],"pricing":{"prompt":"0.000001","completion":"0.000005"},"reasoning":{"mandatory":true,"supported_efforts":["high","low"]}},{"id":"a/blind","architecture":{"input_modalities":["text"],"output_modalities":["text"]},"supported_parameters":["tools"]}]}"#.utf8))
        precondition(list.count == 1 && list[0].name == "X" && list[0].maker == "OpenAI" && list[0].pixels && list[0].reasoning == #"{"effort":"low"}"#)
        precondition(RouterSetup.Preset.allCases.allSatisfy { $0.model.passed != nil } && Set(RouterModel.tested.map(\.id)).count == RouterModel.tested.count)
        // The owner's settings win over ours, and can't break how answers are read.
        var own = RouterSetup(hands: RouterSetup.Preset.fastest.model)
        precondition(own.options(for: own.hands)["service_tier"] as? String == "priority" && own.changes == 0)
        own.tuning.thinking = .high
        own.tuning.json = "{\u{201C}stream\u{201D}: false, \"top_p\": 0.5, \"provider\": {\"sort\": \"price\"}}"
        let sent = own.options(for: own.hands), provider = sent["provider"] as? [String: String]
        precondition((sent["reasoning"] as? [String: String])?["effort"] == "high" && sent["stream"] as? Bool == true && sent["top_p"] as? Double == 0.5)
        precondition(provider?["sort"] == "price" && provider?["data_collection"] == "deny" && own.changes == 2)
        own.tuning.json = "{\"top_p\":"
        precondition(own.options(for: own.hands)["top_p"] == nil && own.changes == 1)
        precondition(try! JSONDecoder().decode(RouterSetup.self, from: JSONEncoder().encode(own)) == own)
        // A name can carry how it runs, and an unlisted one still says who made it.
        precondition(RouterCatalog.find("openai/x:nitro", in: list)?.id == "openai/x:nitro" && RouterCatalog.find("openai/y", in: list) == nil)
        precondition(RouterModel.named("acme/seer").maker == "Acme")
        print("Passed model steps, typing, goodbyes and instant commands")
    }
}
