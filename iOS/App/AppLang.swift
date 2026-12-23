import Foundation
import SwiftUI

/// 应用内界面语言设置（跟随系统 / 简体中文 / English），切换后立即生效，无需重启。
enum AppLang: String, CaseIterable, Identifiable, Sendable {
    case system, zhHans = "zh-Hans", en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }

    var locale: Locale {
        switch self {
        case .system: .autoupdatingCurrent
        case .zhHans: Locale(identifier: "zh-Hans")
        case .en: Locale(identifier: "en")
        }
    }

    var isChinese: Bool {
        switch self {
        case .zhHans: true
        case .en: false
        case .system: (Locale.preferredLanguages.first ?? "en").hasPrefix("zh")
        }
    }
}

final class LanguageStore: ObservableObject {
    static let shared = LanguageStore()
    private static let key = "app.language"

    @Published var current: AppLang {
        didSet { UserDefaults.standard.set(current.rawValue, forKey: Self.key) }
    }

    private let zhBundle: Bundle?

    private init() {
        current = UserDefaults.standard.string(forKey: Self.key).flatMap(AppLang.init) ?? .zhHans
        if let path = Bundle.main.path(forResource: "zh-Hans", ofType: "lproj") {
            zhBundle = Bundle(path: path)
        } else {
            zhBundle = nil
        }
    }

    var locale: Locale { current.locale }
    var isChinese: Bool { current.isChinese }

    func text(_ key: String) -> String {
        guard current.isChinese, let zhBundle else { return key }
        return zhBundle.localizedString(forKey: key, value: key, table: nil)
    }
}

/// 供纯 `String` 计算属性使用的即时翻译 helper；SwiftUI `LocalizedStringKey` 会由 `.environment(\.locale)` 自动切换。
func L(_ key: String) -> String {
    LanguageStore.shared.text(key)
}
