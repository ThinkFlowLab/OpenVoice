/// Shared target-language choices for both the quick picker in the menu
/// bar dropdown and the full Settings window, so the two stay in sync.
/// No "don't translate" entry — that's now a separate hotkey
/// (AppSettings.transcribeHotkeyOption), not a toggle on this list.
///
/// `value` is always the English name, regardless of the UI language —
/// it's what's actually stored in AppSettings.targetLanguage and looked
/// up (case-insensitively) in HostClient's displayName -> ISO code map.
/// Only `label` (what the picker shows) follows the app language. This
/// list is exactly the host's supported set (see /v1/capabilities'
/// `output_languages`); "Custom…" exists for anything else, but only
/// works if it happens to match one of the host's ISO codes.
///
/// `all` is a computed property, not a stored constant, so it re-reads
/// the current app language on every access instead of freezing
/// whichever language was in effect the first time it was touched.
enum LanguagePreset {
    static var all: [(label: String, value: String)] {
        [
            (tr("English", "英语"), "English"),
            (tr("Chinese (Simplified)", "中文（简体）"), "Chinese (Simplified)"),
            (tr("Chinese (Traditional)", "中文（繁体）"), "Chinese (Traditional)"),
            (tr("Cantonese", "粤语"), "Cantonese"),
            (tr("Japanese", "日语"), "Japanese"),
            (tr("Korean", "韩语"), "Korean"),
            (tr("Spanish", "西班牙语"), "Spanish"),
            (tr("French", "法语"), "French"),
            (tr("German", "德语"), "German"),
            (tr("Italian", "意大利语"), "Italian"),
            (tr("Portuguese", "葡萄牙语"), "Portuguese"),
            (tr("Dutch", "荷兰语"), "Dutch"),
            (tr("Russian", "俄语"), "Russian"),
            (tr("Polish", "波兰语"), "Polish"),
            (tr("Czech", "捷克语"), "Czech"),
            (tr("Ukrainian", "乌克兰语"), "Ukrainian"),
            (tr("Turkish", "土耳其语"), "Turkish"),
            (tr("Arabic", "阿拉伯语"), "Arabic"),
            (tr("Hebrew", "希伯来语"), "Hebrew"),
            (tr("Persian", "波斯语"), "Persian"),
            (tr("Hindi", "印地语"), "Hindi"),
            (tr("Bengali", "孟加拉语"), "Bengali"),
            (tr("Marathi", "马拉地语"), "Marathi"),
            (tr("Gujarati", "古吉拉特语"), "Gujarati"),
            (tr("Urdu", "乌尔都语"), "Urdu"),
            (tr("Tamil", "泰米尔语"), "Tamil"),
            (tr("Telugu", "泰卢固语"), "Telugu"),
            (tr("Indonesian", "印尼语"), "Indonesian"),
            (tr("Malay", "马来语"), "Malay"),
            (tr("Vietnamese", "越南语"), "Vietnamese"),
            (tr("Thai", "泰语"), "Thai"),
            (tr("Burmese", "缅甸语"), "Burmese"),
            (tr("Khmer", "高棉语"), "Khmer"),
            (tr("Tagalog", "塔加洛语"), "Tagalog"),
        ]
    }
}
