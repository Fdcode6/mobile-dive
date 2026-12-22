import CryptoKit
import Foundation

/// The voice's files, pinned to one published version and checked one by one.
/// Generated from the files FluidAudio 0.18.8 loads.
public enum VoiceFiles {
    struct Item { let path: String; let size: Int; let sha256: String }
    public enum Problem: Error { case download, damaged }
    private static let sources = [
        "paradee-8m-coreml": "https://huggingface.co/FluidInference/paradee-8m-coreml/resolve/a1e13250e9ef86f8dbd0c411d8e4c7b49e452651/",
        "kokoro": "https://huggingface.co/FluidInference/kokoro-82m-coreml/resolve/2a6fab11d9a58509115c37b56a82a1b3357893b9/",
    ]
    static let items = [
        Item(path: "kokoro/G2PDecoder.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "dbf1767747fdc188222d467a45b04608b396c76c71db3abb18a5fb3680ef9827"),
        Item(path: "kokoro/G2PDecoder.mlmodelc/coremldata.bin", size: 545,
             sha256: "607e960f19b4d9a30317a5a11869fcce84b300a909fcab2cc756c0d98e2dacd9"),
        Item(path: "kokoro/G2PDecoder.mlmodelc/metadata.json", size: 3064,
             sha256: "e54e98484fd60d26f22fd3c4e7fe87b0d92a5d2de1f958cc3c4bb36d4ae06a44"),
        Item(path: "kokoro/G2PDecoder.mlmodelc/model.mil", size: 19737,
             sha256: "fe647c598e0d9454d360b8ee49a59ae57ca147fc5330863ba84ccb90dce482ad"),
        Item(path: "kokoro/G2PDecoder.mlmodelc/weights/weight.bin", size: 828030,
             sha256: "cbaeb4e743359f607ab161af0c6d8a817462fdaec622ee788ef8ef952c5f8214"),
        Item(path: "kokoro/G2PEncoder.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "cf7fbd7e7a65529b2d2bf3941e458a0ab6dff7a298bf48e205a1727c81c26a99"),
        Item(path: "kokoro/G2PEncoder.mlmodelc/coremldata.bin", size: 398,
             sha256: "0f14d46ca9fd06c68b4717294575b2b99449e67d40b7a2c56f926bf05cd90b11"),
        Item(path: "kokoro/G2PEncoder.mlmodelc/metadata.json", size: 2034,
             sha256: "c8e0cfd7f494ac1b3662ff8f1914b2b45f79ffb2791724cdc0576981996732e1"),
        Item(path: "kokoro/G2PEncoder.mlmodelc/model.mil", size: 20392,
             sha256: "8c617e569f37286b056dad800d862dc145be9a95fa9ed43857bb646ba199d7da"),
        Item(path: "kokoro/G2PEncoder.mlmodelc/weights/weight.bin", size: 694592,
             sha256: "6926bcd2827d21fec82839487b987e06f85fd8a6a5bb896bc4f6062461d014ec"),
        Item(path: "kokoro/g2p_vocab.json", size: 1665,
             sha256: "295ed64b86c2820cd665b0602ae50c6947c0e82ac643082873e0be87dca282ce"),
        Item(path: "kokoro/us_lexicon_cache.json", size: 10444631,
             sha256: "6b36ba313202227d6914ad32cd684a0304bd2757e9ec4158ea7bc36ec40e224e"),
        Item(path: "paradee-8m-coreml/v1.3/g2p/ParadeeG2P.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "81b442907f4f6c229168d83d971877f7f3cc7ca843c17ed422db11b31c05c7b7"),
        Item(path: "paradee-8m-coreml/v1.3/g2p/ParadeeG2P.mlmodelc/coremldata.bin", size: 529,
             sha256: "3ddf1fb5231131d05ced2dc0c7f3e3e6ef830dd31834784ff93d2707ca5dc470"),
        Item(path: "paradee-8m-coreml/v1.3/g2p/ParadeeG2P.mlmodelc/metadata.json", size: 2766,
             sha256: "997f0089dc1db50047c62907553320b4492940f186c4b317836e6f2a6e1ce66e"),
        Item(path: "paradee-8m-coreml/v1.3/g2p/ParadeeG2P.mlmodelc/model.mil", size: 40430,
             sha256: "0ba2789354a893fcb9c58b811e2555f1daffb428b310c6be764bc4b51a53cc51"),
        Item(path: "paradee-8m-coreml/v1.3/g2p/ParadeeG2P.mlmodelc/weights/weight.bin", size: 1221876,
             sha256: "c00f4cd57d44e63102186b115b9f05da146855d7b6ce08391d386f285b6226a8"),
        Item(path: "paradee-8m-coreml/v1.3/g2p/paradee_g2p.json", size: 2777148,
             sha256: "86694d99fb88dbd915d9ffd28b34f3d1d1945f50ee54f4ba87ef9b41d7a2a18b"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeAcoustic.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "6791d4a84006af87dcba8d85c8ac2f7667662128e2832beee387d337bfd8aca2"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeAcoustic.mlmodelc/coremldata.bin", size: 581,
             sha256: "2d49be0db5ec5116e93ec75c41345094129e21cf1553250f1e3d9e4974793b37"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeAcoustic.mlmodelc/metadata.json", size: 4084,
             sha256: "fb1f9c81e8aa81e08aec394e04b57658f63fd842345db4b0d9adb1111d5d9c42"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeAcoustic.mlmodelc/model.mil", size: 316428,
             sha256: "5a164b41893f7cd375e7eba2905d2e23cff2917924439bce8eb5686945540d3a"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeAcoustic.mlmodelc/weights/weight.bin", size: 8101784,
             sha256: "54dea375df904f7ef2225797b3f6601ad80c7b1e2b836dd56ab7eeac912f561c"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeText.mlmodelc/analytics/coremldata.bin", size: 243,
             sha256: "b975ca217816070bb585738391dda57f3e001601ad75d85689b72f874ef4eb7c"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeText.mlmodelc/coremldata.bin", size: 630,
             sha256: "db50ffbc4802e6739e0c0d9677f9a6220df03e32de04285cabfc79dce015c908"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeText.mlmodelc/metadata.json", size: 3380,
             sha256: "dd108d5139c862afa9c7ebd3cb31af34d787f2e9c38d6c70ca80862f925a7d43"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeText.mlmodelc/model.mil", size: 121537,
             sha256: "5fae742c33329b76096803e8fb329a4b490c4c16d2fb95b9233b284b887dc0fe"),
        Item(path: "paradee-8m-coreml/v1.3/int8/ParadeeText.mlmodelc/weights/weight.bin", size: 3139264,
             sha256: "d8133156494167847d4a556498238387f65e0bf706aa183fde4512341631947c"),
        Item(path: "paradee-8m-coreml/v1.3/int8/vocab.json", size: 1260,
             sha256: "3534d2a750475ae3df95830c11c00ffb4697622bf30622442aad0d603a456b68"),
    ]
    public static let bytes = items.reduce(0) { $0 + $1.size }

    /// Every file is there in full. Their contents were checked on arrival.
    public static func complete(in folder: URL) -> Bool {
        items.allSatisfy { item in
            (try? FileManager.default.attributesOfItem(atPath: folder.appending(path: item.path).path)[.size] as? Int) == item.size
        }
    }

    /// Picks up where an earlier try stopped.
    public static func download(to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var place = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? place.setResourceValues(values)
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var done = 0
        for item in items {
            let target = folder.appending(path: item.path)
            let size = try? files.attributesOfItem(atPath: target.path)[.size] as? Int
            if size != item.size {
                let cut = item.path.firstIndex(of: "/")!, top = String(item.path[..<cut])
                guard let base = sources[top], let url = URL(string: base + item.path[item.path.index(after: cut)...]) else { throw Problem.download }
                let start = done
                let data = try await fetch(url, session) { progress(Double(start + min($0, item.size)) / Double(bytes)) }
                guard data.count == item.size, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == item.sha256 else {
                    throw Problem.damaged
                }
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
            done += item.size
            progress(Double(done) / Double(bytes))
        }
    }

    private static func fetch(_ url: URL, _ session: URLSession, received: @escaping @Sendable (Int) -> Void) async throws -> Data {
        for attempt in 1...3 {
            do {
                let watcher = Watcher(received)
                let (file, response) = try await session.download(from: url, delegate: watcher)
                defer { try? FileManager.default.removeItem(at: file) }
                if (response as? HTTPURLResponse)?.statusCode == 200 { return try Data(contentsOf: file) }
            } catch {
                try Task.checkCancellation()
                if attempt == 3 { throw Problem.download }
            }
            try await Task.sleep(for: .seconds(attempt))
        }
        throw Problem.download
    }
    private final class Watcher: NSObject, URLSessionDownloadDelegate {
        let received: @Sendable (Int) -> Void
        init(_ received: @escaping @Sendable (Int) -> Void) { self.received = received }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytes: Int64,
                        totalBytesWritten total: Int64, totalBytesExpectedToWrite: Int64) { received(Int(total)) }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
