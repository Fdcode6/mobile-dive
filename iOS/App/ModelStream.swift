import Foundation

struct ModelStep {
    var id = ""
    var name = ""
    var arguments = ""
    var done = false

    static func append(_ call: ModelStream.Piece.Call, to steps: inout [ModelStep]) throws {
        guard call.index >= 0, call.index <= steps.count else { throw URLError(.cannotParseResponse) }
        if call.index == steps.count { steps.append(ModelStep()) }
        guard !steps[call.index].done else { return }
        if let id = call.id, !id.isEmpty { steps[call.index].id = id }
        steps[call.index].name += call.name ?? ""
        steps[call.index].arguments += call.arguments ?? ""
    }

    var complete: Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) is [String: Any]
    }

    /// Only completed calls with a corresponding result may appear in the next request.
    static func paired<T>(_ outcomes: [T], step: KeyPath<T, ModelStep>) -> [T] {
        var ids = Set<String>()
        return outcomes.filter {
            let call = $0[keyPath: step]
            return call.complete && ids.insert(call.id).inserted
        }
    }

    var toolCall: [String: Any] {
        ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]]
    }
}

/// 火山方舟 / OpenAI 兼容流式响应末尾 `usage` 字段的精确 Token 统计。
struct ModelTokenUsage: Codable, Equatable, Sendable {
    let promptTokens: Int
    let cachedTokens: Int
    let completionTokens: Int
    let reasoningTokens: Int

    var uncachedPromptTokens: Int { max(0, promptTokens - cachedTokens) }
    var totalTokens: Int { promptTokens + completionTokens }

    static func parse(_ dict: [String: Any]) -> ModelTokenUsage? {
        let prompt = dict["prompt_tokens"] as? Int
        let completion = dict["completion_tokens"] as? Int
        guard prompt != nil || completion != nil else { return nil }
        let p = max(0, prompt ?? 0)
        let c = max(0, completion ?? 0)
        let rawCached = (dict["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int ?? 0
        let cached = min(p, max(0, rawCached))
        let reasoning = max(0, (dict["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int ?? 0)
        return ModelTokenUsage(
            promptTokens: p,
            cachedTokens: cached,
            completionTokens: c,
            reasoningTokens: reasoning
        )
    }
}

/// Per-request state. Both URLSession readers and both timers enter on the main actor.
@MainActor final class ModelStream {
    struct Piece: Sendable {
        struct Call: Sendable {
            let index: Int
            let id, name, arguments: String?
        }
        let text: String?
        let reasoning: String?
        let calls: [Call]
    }
    struct HTTPError: Error {
        let status: Int
        var fatal: Bool { [400, 401, 402, 403, 404].contains(status) }
    }
    struct Moved: Error {}
    typealias Stream = AsyncThrowingStream<Piece, Error>
    typealias Reader = @MainActor (Int, URLSession, @MainActor (String) throws -> Bool) async throws -> Void
    private let read: Reader
    private let cost: (Double) -> Void
    private let usage: (ModelTokenUsage) -> Void
    private let moved: () -> Bool
    private let feed: Stream.Continuation
    private var sessions = [Int: URLSession]()
    private var readers = [Int: Task<Void, Never>]()
    private var backupTimer: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var backupLaunched = false
    private var winnerID: Int?
    private var lastModelEventAt = ContinuousClock.now
    private var finished = false
    private var emittedAction = false
    private var receivedFinish = false

    private init(feed: Stream.Continuation, cost: @escaping (Double) -> Void,
                 usage: @escaping (ModelTokenUsage) -> Void,
                 moved: @escaping () -> Bool, read: @escaping Reader) {
        self.feed = feed
        self.cost = cost
        self.usage = usage
        self.moved = moved
        self.read = read
    }

    static func start(backupDelay: Duration = .milliseconds(2800), silence: Duration = .milliseconds(6500),
                      cost: @escaping (Double) -> Void = { _ in },
                      usage: @escaping (ModelTokenUsage) -> Void = { _ in },
                      moved: @escaping () -> Bool = { false },
                      read: @escaping Reader) -> Stream {
        let (stream, feed) = Stream.makeStream()
        let race = ModelStream(feed: feed, cost: cost, usage: usage, moved: moved, read: read)
        feed.onTermination = { [weak race] _ in Task { @MainActor in race?.stop() } }
        race.launch(0)
        race.backupTimer = Task {
            do { try await Task.sleep(for: backupDelay) } catch { return }
            race.backup()
        }
        race.watchdog = Task {
            while !Task.isCancelled {
                if !race.emittedAction, race.moved() { race.finish(Moved()); return }
                if ContinuousClock.now - race.lastModelEventAt >= silence {
                    race.finish(URLError(.timedOut)); return
                }
                try? await Task.sleep(for: .milliseconds(45))
            }
        }
        return stream
    }

    private func backup() {
        guard !finished, winnerID == nil, !backupLaunched else { return }
        backupLaunched = true
        backupTimer?.cancel()
        launch(1)
    }

    private func launch(_ id: Int) {
        let session = URLSession(configuration: .ephemeral)
        sessions[id] = session
        readers[id] = Task {
            do {
                try Task.checkCancellation()
                try await read(id, session) { line in try self.receive(line, from: id) }
                guard !finished, sessions[id] != nil else { return }
                if winnerID == id {
                    finish(receivedFinish ? nil : URLError(.networkConnectionLost))
                } else {
                    // Empty [DONE] and heartbeat-only EOF cannot beat a live peer.
                    cancel(id)
                    if id == 0 && !backupLaunched { backup() }
                    if backupLaunched && sessions.isEmpty { finish(URLError(.badServerResponse)) }
                }
            } catch {
                guard !finished, sessions[id] != nil else { return }
                cancel(id)
                if winnerID == id || (error as? HTTPError)?.fatal == true {
                    finish(error)
                } else if id == 0, let url = error as? URLError,
                          [.timedOut, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                           .dnsLookupFailed, .notConnectedToInternet, .resourceUnavailable].contains(url.code) {
                    backup()
                    if sessions.isEmpty { finish(error) }
                } else if sessions.isEmpty {
                    finish(error)
                }
            }
        }
    }

    private func receive(_ line: String, from id: Int) throws -> Bool {
        guard !finished, sessions[id] != nil, winnerID == nil || winnerID == id else { return false }
        guard line.hasPrefix("data:") else { return true }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            if winnerID == id { finish(nil) }
            return false
        }
        guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return true }
        if let error = event["error"] as? [String: Any] {
            throw HTTPError(status: error["code"] as? Int ?? 500)
        }
        let choice = (event["choices"] as? [[String: Any]])?.first
        let delta = choice?["delta"] as? [String: Any]
        let calls: [Piece.Call] = (delta?["tool_calls"] as? [[String: Any]] ?? []).compactMap { call in
            let fn = call["function"] as? [String: Any]
            let part = Piece.Call(index: call["index"] as? Int ?? 0, id: call["id"] as? String,
                                  name: fn?["name"] as? String, arguments: fn?["arguments"] as? String)
            return [part.id, part.name, part.arguments].contains { $0?.isEmpty == false } ? part : nil
        }
        let piece = Piece(text: delta?["content"] as? String, reasoning: delta?["reasoning_content"] as? String, calls: calls)
        let output = !calls.isEmpty || piece.text?.isEmpty == false
        if output || piece.reasoning?.isEmpty == false {
            if winnerID == nil {
                winnerID = id
                backupTimer?.cancel()
                cancel(1 - id)
            }
            lastModelEventAt = .now
            emittedAction = emittedAction || output
            if case .terminated = feed.yield(piece) { stop(); return false }
        }
        if winnerID == id {
            if (choice?["finish_reason"] as? String)?.isEmpty == false { receivedFinish = true }
            if let usageDict = event["usage"] as? [String: Any] {
                if let amount = usageDict["cost"] as? Double { cost(amount) }
                if let parsedUsage = ModelTokenUsage.parse(usageDict) { usage(parsedUsage) }
            }
        }
        return true
    }

    private func cancel(_ id: Int) {
        readers.removeValue(forKey: id)?.cancel()
        sessions.removeValue(forKey: id)?.invalidateAndCancel()
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        stop()
        feed.finish(throwing: error)
    }

    private func stop() {
        finished = true
        backupTimer?.cancel()
        watchdog?.cancel()
        cancel(0)
        cancel(1)
    }
}
