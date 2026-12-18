import Foundation
import Security
import Network
import SwiftUI
import VisionKit
import AVFoundation

/// The bootstrap file is delivered locally by the Mac installer. A scanned
/// code uses the same schema. Neither form is registered as a system URL.
enum Pairing {
    enum Issue: Error { case invalid, keychain }
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "io.github.pallavag.skydive.live",
        kSecAttrAccount as String: "pairedMac",
    ]

    static func fromCode(_ code: String) throws -> LiveConfig {
        let prefix = "skydive-live://pair?v=1#"
        guard code.hasPrefix(prefix), code.utf8.count <= 8192 else { throw Issue.invalid }
        var text = String(code.dropFirst(prefix.count))
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text) else { throw Issue.invalid }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> LiveConfig {
        let c = try JSONDecoder().decode(LiveConfig.self, from: data)
        guard c.isValid, !c.name.isEmpty, c.name.count <= 128,
              !c.name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw Issue.invalid }
        return c
    }

    static func load() throws -> LiveConfig? {
        var url = URL.documentsDirectory.appending(path: "live.json")
        if FileManager.default.fileExists(atPath: url.path) {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            let data = try Data(contentsOf: url)
            let config = try parse(data)
            try save(config)
            try FileManager.default.removeItem(at: url)
            return config
        }
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Issue.keychain }
        return try parse(data)
    }

    static func save(_ config: LiveConfig) throws {
        guard config.isValid else { throw Issue.invalid }
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(config),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let q = query.merging(attributes) { _, new in new }
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Issue.keychain }
        } else if status != errSecSuccess { throw Issue.keychain }

        // Ask for Local Network while the user is pairing, before the system
        // screen picker could obscure the prompt. No microphone or media starts.
        let browser = NWBrowser(for: .bonjour(type: LiveConfig.serviceType, domain: "local."), using: .tcp)
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { browser.cancel() }
    }

    static func forget() throws {
        let url = URL.documentsDirectory.appending(path: "live.json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Issue.keychain }
    }
}

struct PairScanner: UIViewControllerRepresentable {
    var selected: (String?) -> Void
    final class Observer: NSObject, DataScannerViewControllerDelegate {
        var selected: ((String?) -> Void)?
        init(_ selected: @escaping (String?) -> Void) { self.selected = selected }

        @MainActor func finish(_ scanner: DataScannerViewController, _ code: String?) {
            scanner.stopScanning()
            let callback = selected
            selected = nil
            callback?(code)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case let .barcode(code) = item, let value = code.payloadStringValue {
                    finish(dataScanner, value)
                    return
                }
            }
        }
        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(dataScanner, nil)
        }
    }

    func makeCoordinator() -> Observer { Observer(selected) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .accurate, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        DispatchQueue.main.async { [weak scanner] in
            guard let scanner else { return }
            do { try scanner.startScanning() }
            catch { context.coordinator.finish(scanner, nil) }
        }
        return scanner
    }
    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Observer) {
        coordinator.selected = nil
        vc.stopScanning()
    }
}
