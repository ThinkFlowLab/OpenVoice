import SwiftUI

/// Shared by Settings and the walkthrough. The order determines the fallback.
struct TranslationSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var supervisor = HostSupervisor.shared

    private var firstLanguage: Binding<String> {
        Binding(get: { settings.targetLanguage }, set: { code in
            // Picking the second language first reverses the pair.
            if code == settings.pairedLanguage { settings.pairedLanguage = settings.targetLanguage }
            settings.targetLanguage = code
        })
    }

    var body: some View {
        let choices = supervisor.hostIsUsable ? supervisor.translationPairs[settings.targetLanguage] ?? [] : []
        let unavailable = settings.pairedLanguage.map { !choices.contains($0) } ?? false
        Picker(settings.pairedLanguage == nil ? tr("Translate to", "翻译目标语言") : tr("First language", "第一语言"),
               selection: firstLanguage) {
            ForEach(LanguagePreset.all, id: \.code) { preset in
                Text(preset.label).tag(preset.code)
            }
        }
        if !supervisor.translationPairs.isEmpty || settings.pairedLanguage != nil {
            Picker(tr("Second language", "第二语言"), selection: $settings.pairedLanguage) {
                Text(tr("None (single language)", "无（单一语言）")).tag(nil as String?)
                ForEach(LanguagePreset.all.filter { choices.contains($0.code) || $0.code == settings.pairedLanguage }, id: \.code) { preset in
                    Text(preset.label).tag(Optional(preset.code))
                }
            }
        }
        if unavailable {
            Text(tr("This pair is unavailable. Choose another pair or set Second language to None.",
                    "暂时无法使用这组语言。请选择其他语言组合或将「第二语言」设为「无」。"))
                .font(.caption)
                .foregroundStyle(.orange)
        } else if !choices.isEmpty {
            Text(tr("Choose two languages to translate each sentence into the other. For other languages or uncertain speech, OpenVoice uses the first language.",
                    "选择两种语言，每句话都会翻译成另一种语言。说其他语言或无法确定语言时，OpenVoice 会翻译成第一语言。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(tr("Translate turns everything you say into the language you choose.",
                    "使用「翻译」时，你说的所有内容都会翻译成所选语言。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
