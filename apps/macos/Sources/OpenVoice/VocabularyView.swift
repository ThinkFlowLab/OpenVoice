import SwiftUI

/// The Vocabulary tab: names, jargon and abbreviations the speech model
/// should expect (see Vocabulary).
struct VocabularyView: View {
    @ObservedObject private var vocabulary = Vocabulary.shared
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
                    .disabled(!vocabulary.canAdd(newWord))
            }
            if let problem = vocabulary.problem(newWord) {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if vocabulary.words.isEmpty {
                ContentUnavailableView(
                    tr("No words yet", "暂无词条"),
                    systemImage: "text.book.closed",
                    description: Text(tr("Words you add will show up here.", "添加的词语会出现在这里。"))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // A button per row: List's .onDelete needs swipe-to-delete
                // (iOS only) or a selection binding, so on macOS nothing
                // could trigger it.
                List {
                    ForEach(vocabulary.words, id: \.self) { word in
                        HStack {
                            Text(word)
                            Spacer()
                            Button {
                                vocabulary.remove(word)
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

    /// Clears the field only once the word is in: one that can't be added
    /// stays, with the reason under it.
    private func addWord() {
        guard vocabulary.canAdd(newWord) else { return }
        vocabulary.add(newWord)
        newWord = ""
    }
}
