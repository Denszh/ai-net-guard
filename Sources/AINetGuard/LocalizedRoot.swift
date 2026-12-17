import SwiftUI

/// 界面语言根视图：监听设置里的 `uiLanguage` 变更，即时刷新 SwiftUI 文案、
/// Localizable.strings 与 L10n.t 动态文案，无需重启。
struct LocalizedRoot<Content: View>: View {
    @AppStorage(L10n.overrideKey) private var uiLanguage = ""
    private let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        let language = L10n.effectiveLanguage(
            override: uiLanguage,
            preferredLanguages: Locale.preferredLanguages
        )
        content()
            .environment(\.locale, Locale(identifier: language))
            .id(language)
    }
}
