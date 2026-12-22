#if DEBUG
import SwiftUI
import UIKit
import WebKit
import CoreImage

/// Development builds only. Times every local part of an action on an already
/// paired phone: the foreground lookup, taps, scrolls, typing, one trip to the
/// Home Screen and back, and preparing a frame. It touches nothing but its own
/// controls, records only numbers, and contacts no server.
///
///     xcrun devicectl device process launch --device <id> <bundle id> -- -selfcheck speed
struct SpeedCheckView: UIViewControllerRepresentable {
    let done: ([String: Any]) -> Void
    func makeUIViewController(context: Context) -> SpeedCheck { SpeedCheck(report: done) }
    func updateUIViewController(_ controller: SpeedCheck, context: Context) {}
}

@MainActor final class SpeedCheck: UIViewController, UIScrollViewDelegate {
    private let report: ([String: Any]) -> Void
    private var results = [String: Any]()
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private var pid: Int32 { ProcessInfo.processInfo.processIdentifier }
    private var stage: UIView?
    private var presses = [Double]()
    private var released: CGFloat?
    private var activeAt = 0.0

    init(report: @escaping ([String: Any]) -> Void) {
        self.report = report
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        view.backgroundColor = .systemBackground
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.activeAt = ProcessInfo.processInfo.systemUptime }
        }
        Task { await run() }
    }

    private func note(_ key: String, _ value: Any) { results[key] = value; report(results) }
    private func spread(_ values: [Double]) -> String {
        let v = values.sorted()
        guard !v.isEmpty else { return "none" }
        func at(_ p: Double) -> String { String(format: "%.1f", v[min(v.count - 1, Int(Double(v.count) * p))] * 1000) }
        return "median \(at(0.5)) p95 \(at(0.95)) max \(at(1)) ms, n \(v.count)"
    }
    private func display(_ next: UIView) {
        stage?.removeFromSuperview()
        next.frame = view.bounds
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next)
        stage = next
    }
    private func fraction(_ target: UIView) -> (Double, Double) {
        let p = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        let size = view.window?.bounds.size ?? view.bounds.size
        return (p.x / size.width, p.y / size.height)
    }
    private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private func run() async {
        note("done", false)
        defer { note("done", true) }
        guard let pairing = try? PairStore.read() else { note("error", "not paired"); return }
        let path = FlightPath(), tunnel = RecoveryTunnel()
        let link = FlightConnector(route: tunnel, driver: FlightDriver(), path: path,
                                   host: .init(check: {}, waitActive: { _ in }, say: { _ in }))
        do {
            try await tunnel.start()
            try await link.open(pairing)
            let driver = link.driver
            let t = now
            await driver.prepare()
            note("prepare", spread([now - t]))
            _ = await driver.current(budget: 3800)
            await lookups("lookupHere", driver)
            await taps("tap", driver)
            await scrolls("scroll", driver)
            await busy(driver)
            await typing("type", driver)
            await frames()
            await trip(driver)
        } catch { note("error", (error as? FlightFault)?.label ?? "\(error)") }
        await link.driver.close()
        note("routeClosed", await link.route.close())
        path.close()
    }

    private func lookups(_ name: String, _ driver: FlightDriver, count: Int = 40) async {
        var times = [Double](), failed = 0
        for _ in 0..<count {
            let t = now
            if await driver.current()?.valid == true { times.append(now - t) } else { failed += 1 }
        }
        note(name, spread(times) + (failed > 0 ? ", failed \(failed)" : ""))
    }

    private func taps(_ name: String, _ driver: FlightDriver, count: Int = 16) async {
        let board = UIView()
        var config = UIButton.Configuration.filled()
        config.title = "Speed check"
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            presses.append(now)
        })
        button.translatesAutoresizingMaskIntoConstraints = false
        board.addSubview(button)
        display(board)
        NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: board.centerXAnchor),
                                     button.centerYAnchor.constraint(equalTo: board.centerYAnchor),
                                     button.widthAnchor.constraint(equalToConstant: 220), button.heightAnchor.constraint(equalToConstant: 80)])
        await pause(300)
        let (x, y) = fraction(button)
        var calls = [Double](), landed = [Double](), missed = 0
        for index in 0..<count {
            presses.removeAll()
            let t = now
            let sent = await driver.issue(.tap(x, y), before: t + 1.5)
            calls.append(now - t)
            let limit = now + 0.6
            while presses.isEmpty, now < limit { await pause(2) }
            if sent == .sent, let first = presses.first { if index > 0 { landed.append(first - t) } else { note(name + "First", spread([first - t])) } } else { missed += 1 }
            await pause(120)
        }
        note(name + "Call", spread(calls))
        note(name + "Landed", spread(landed) + ", missed \(missed)")
        // Back to back, the way a keypad sequence arrives.
        presses.removeAll()
        let t = now
        for _ in 0..<8 { _ = await driver.issue(.tap(x, y), before: now + 1.5) }
        let spent = now - t
        await pause(300)
        note(name + "Burst", String(format: "%d of 8 in %.0f ms", presses.count, spent * 1000))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { released = scrollView.contentOffset.y }

    private func scrolls(_ name: String, _ driver: FlightDriver, repeats: Int = 2) async {
        let web = WKWebView()
        display(web)
        web.loadHTMLString("<meta name=viewport content='width=device-width'><body style='font:20px -apple-system'>" +
                           (1...900).map { "<p>Line \($0) of the speed check</p>" }.joined(), baseURL: nil)
        await pause(900)
        web.scrollView.delegate = self
        // The three sizes PilotCursor makes from computer.scroll.
        for (label, distance, seconds) in [("Small", 0.09, 0.16), ("Medium", 0.27, 0.16), ("Large", 0.70, 0.16)] {
            var calls = [Double](), over = [Int](), moved = [Int]()
            for turn in 0..<(repeats * 2) {
                let down = turn % 2 == 0
                if down && turn == 0 { web.scrollView.setContentOffset(CGPoint(x: 0, y: 6000), animated: false); await pause(150) }
                let a = 0.5 + (down ? distance : -distance) / 2
                released = nil
                let from = web.scrollView.contentOffset.y, t = now
                _ = await driver.issue(.drag(0.5, a, 0.5, 1 - a, seconds), before: t + 1.5)
                calls.append(now - t)
                await pause(60)
                let lift = released ?? web.scrollView.contentOffset.y
                await pause(840)
                over.append(Int(abs(web.scrollView.contentOffset.y - lift).rounded()))
                moved.append(Int(abs(web.scrollView.contentOffset.y - from).rounded()))
            }
            note(name + label, "\(spread(calls)), moved \(moved), after release \(over)")
        }
        web.scrollView.delegate = nil
    }

    /// A long web page can take most of a second to answer a lookup. Taps and
    /// scrolls must not wait for it.
    private func busy(_ driver: FlightDriver) async {
        let web = WKWebView()
        display(web)
        web.loadHTMLString("<meta name=viewport content='width=device-width'><body style='font:20px -apple-system'><script>hits=0</script>" +
                           "<button style='position:fixed;top:45%;left:20%;width:60%;height:80px;font-size:24px' onclick='hits++'>Speed</button>" +
                           (1...900).map { "<p>Line \($0) of the speed check</p>" }.joined(), baseURL: nil)
        await pause(1200)
        // Away from the ends: a tap on a page that is bouncing back only stops it.
        web.scrollView.setContentOffset(CGPoint(x: 0, y: 6000), animated: false)
        await pause(200)
        var looks = [Double](), failed = 0, calls = [Double](), drags = [Double]()
        let monitor = Task {
            while !Task.isCancelled {
                let t = now
                if await driver.current(budget: 2000)?.valid == true { looks.append(now - t) } else { failed += 1 }
                await pause(250)
            }
        }
        var trail = "", counted = 0
        for turn in 0..<12 {
            var t = now
            if await driver.issue(.tap(0.5, 0.5), before: t + 1.5) == .sent { calls.append(now - t) }
            await pause(380)
            let total = (try? await web.evaluateJavaScript("hits") as? Int) ?? 0
            trail += total > counted ? "+" : "-"
            counted = total
            if turn % 3 == 0 {
                trail += "s"
                let a = turn % 2 == 0 ? 0.635 : 0.365
                t = now
                if await driver.issue(.drag(0.5, a, 0.5, 1 - a, 0.16), before: t + 1.5) == .sent { drags.append(now - t) }
                await pause(200)
            }
        }
        await pause(300)
        monitor.cancel()
        await monitor.value
        let hits = try? await web.evaluateJavaScript("hits") as? Int
        note("busyTap", spread(calls) + ", clicked \(hits ?? -1) of 12 \(trail)")
        note("busyScroll", spread(drags))
        note("busyLookup", spread(looks) + ", failed \(failed)")
    }

    private func typing(_ name: String, _ driver: FlightDriver) async {
        let board = UIView()
        let field = UITextView(frame: CGRect(x: 20, y: 100, width: view.bounds.width - 40, height: 140))
        field.font = .systemFont(ofSize: 20)
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        board.addSubview(field)
        display(board)
        field.becomeFirstResponder()
        await pause(900)
        let text = "Best pizza near me? 24/7 Hello World 1234567890"
        for turn in 0..<2 {
            field.text = ""
            await pause(100)
            let t = now
            _ = await driver.issue(.text(text), before: t + 1.5)
            let sent = now - t
            let limit = now + 6
            while field.text.count < text.count, now < limit { await pause(5) }
            note(name + "\(turn)", String(format: "%d characters sent in %.0f ms, all shown after %.0f ms, %@", text.count, sent * 1000,
                                         (now - t) * 1000, field.text == text ? "exact" : "wrong: \(field.text.count)"))
        }
        field.resignFirstResponder()
        await pause(300)
    }

    private func frames() async {
        let width = 706, height = 1536
        guard let screen = Self.picture(width, height) else { note("frame", "unavailable"); return }
        var convert = [Double](), contrast = [Double](), prepare = [Double]()
        let context = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let renderer = SkydiveRenderer(width: width, height: height)
        for _ in 0..<12 {
            var t = now
            let source = CIImage(cvPixelBuffer: screen)
            guard let image = context.createCGImage(source, from: source.extent, format: .RGBA8, colorSpace: space) else { continue }
            convert.append(now - t); t = now
            _ = ScreenFrame.hasContrast(image)
            contrast.append(now - t); t = now
            _ = await renderer.prepare(image, time: Date(), compareWith: nil)
            prepare.append(now - t)
        }
        note("frameConvert", spread(convert)); note("frameContrast", spread(contrast)); note("framePrepare", spread(prepare))
    }
    static func picture(_ width: Int, _ height: Int) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let made, CVPixelBufferLockBaseAddress(made, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let stride = CVPixelBufferGetBytesPerRow(made)
        guard let base = CVPixelBufferGetBaseAddress(made)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<height { for x in 0..<stride { base[y * stride + x] = UInt8(truncatingIfNeeded: (x / 24) * 31 ^ (y / 18) * 57) } }
        return made
    }

    /// Home, then this app again. The lookups in between run in the background,
    /// which is where a session lives.
    private func trip(_ driver: FlightDriver) async {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Mobile Dive"
        var t = now
        note("resolveOwnName", await driver.resolve(name) == Bundle.main.bundleIdentifier)
        note("resolveFirst", spread([now - t]))
        t = now
        _ = await driver.resolve("Calculator")
        note("resolveSecond", spread([now - t]))
        let grace = UIApplication.shared.beginBackgroundTask(withName: "Speed check")
        defer { UIApplication.shared.endBackgroundTask(grace) }
        t = now
        guard await driver.issueHomeFromFlight(before: now + 1.4) == .sent else { note("home", "not sent"); return }
        note("homeCall", spread([now - t]))
        var other: Int32 = 0
        while now - t < 5 {
            if let front = await driver.current(), front.valid, let top = front.pid, top != pid { other = top; break }
        }
        note("homeSeen", spread([now - t]))
        await pause(900)
        await lookups("lookupAway", driver)
        guard other > 0 else { return }
        let front = await driver.current()?.pid ?? other
        t = now; activeAt = 0
        let opened = await driver.issue(.open(name), app: Bundle.main.bundleIdentifier, before: now + 3)
        note("openCall", spread([now - t]) + (opened == .sent ? "" : ", not sent"))
        while now - t < 5 {
            if let next = await driver.current(), next.valid, next.pid == pid { break }
        }
        note("openSeen", spread([now - t]))
        while activeAt == 0, now - t < 5 { await pause(10) }
        note("openActive", activeAt > 0 ? spread([activeAt - t]) : "never")
    }
}
#endif
