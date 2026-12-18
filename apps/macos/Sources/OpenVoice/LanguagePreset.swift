/// The languages Translate can translate into: the host's `output_language`
/// codes (`/v1/capabilities` lists them). Only `label` follows the app
/// language; `code` is what is stored and sent.
enum LanguagePreset {
    static let defaultCode = "en"

    // Keep in sync with apps/harmonyos/entry/src/main/ets/TranslationPreferences.ets.
    @MainActor static var all: [(label: String, code: String)] {
        [
            (tr("English", "英语"), "en"),
            (tr("Chinese (Simplified)", "中文（简体）"), "zh"),
            (tr("Chinese (Traditional)", "中文（繁体）"), "zh-Hant"),
            (tr("Cantonese", "粤语"), "yue"),
            (tr("Japanese", "日语"), "ja"),
            (tr("Korean", "韩语"), "ko"),
            (tr("Spanish", "西班牙语"), "es"),
            (tr("French", "法语"), "fr"),
            (tr("German", "德语"), "de"),
            (tr("Italian", "意大利语"), "it"),
            (tr("Portuguese", "葡萄牙语"), "pt"),
            (tr("Dutch", "荷兰语"), "nl"),
            (tr("Russian", "俄语"), "ru"),
            (tr("Polish", "波兰语"), "pl"),
            (tr("Czech", "捷克语"), "cs"),
            (tr("Ukrainian", "乌克兰语"), "uk"),
            (tr("Turkish", "土耳其语"), "tr"),
            (tr("Arabic", "阿拉伯语"), "ar"),
            (tr("Hebrew", "希伯来语"), "he"),
            (tr("Persian", "波斯语"), "fa"),
            (tr("Hindi", "印地语"), "hi"),
            (tr("Bengali", "孟加拉语"), "bn"),
            (tr("Marathi", "马拉地语"), "mr"),
            (tr("Gujarati", "古吉拉特语"), "gu"),
            (tr("Urdu", "乌尔都语"), "ur"),
            (tr("Tamil", "泰米尔语"), "ta"),
            (tr("Telugu", "泰卢固语"), "te"),
            (tr("Indonesian", "印尼语"), "id"),
            (tr("Malay", "马来语"), "ms"),
            (tr("Vietnamese", "越南语"), "vi"),
            (tr("Thai", "泰语"), "th"),
            (tr("Burmese", "缅甸语"), "my"),
            (tr("Khmer", "高棉语"), "km"),
            (tr("Tagalog", "塔加洛语"), "tl"),
        ]
    }
}
