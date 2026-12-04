import SwiftUI

/// "个人词库" tab — words/names/jargon the user adds to help the ASR
/// backend get tricky terms right (see VocabularyStore.dictionaryPayload).
struct VocabularyView: View {
    @ObservedObject private var store = VocabularyStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var newWord = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Add names, jargon, or abbreviations that are easy to mis-hear — they're sent to the recognition model as a vocabulary hint on every transcription.",
                    "添加人名、专业术语、缩写等容易被识别错的词，转写时会作为提示词发给识别模型，帮助它选对拼写。"))
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack {
                TextField(tr("Add a word…", "添加词语…"), text: $newWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addWord)
                Button(tr("Add", "添加"), action: addWord)
                    .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if store.words.isEmpty {
                ContentUnavailableView(
                    tr("No words yet", "暂无词条"),
                    systemImage: "text.book.closed",
                    description: Text(tr("Words you add will show up here.", "添加的词语会出现在这里。"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Plain Text rows + .onDelete used to be here, but that
                // relies on swipe-to-delete (iOS-only) or a row-selection
                // binding this List doesn't have — on macOS there was no
                // way to actually trigger it. Explicit per-row button
                // instead.
                List {
                    ForEach(store.words, id: \.self) { word in
                        HStack {
                            Text(word)
                            Spacer()
                            Button {
                                store.remove(word)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help(tr("Remove", "删除"))
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
        .frame(minWidth: 480, minHeight: 360)
    }

    private func addWord() {
        store.add(newWord)
        newWord = ""
    }
}
