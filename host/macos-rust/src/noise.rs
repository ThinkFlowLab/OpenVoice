// Sounds the recognizer writes as words, as the Python host removes them
// (host/sessions/noise.py): a cough or a sneeze comes back as "Cough." or
// "(coughs)", and an utterance of only hesitation ("嗯。") is noise. Applied
// to every transcript before any mode, as in Python. Checked against the
// Python function itself (tests/fixtures/noise-parity.json).
use crate::casefold::EXCEPTIONS;
use regex::{Captures, Regex};
use std::sync::LazyLock;

// Python's `\s` and str.strip(): Unicode whitespace plus the four ASCII
// separators (U+001C–U+001F) that Python also counts.
const SPACE: &str = r"[\s\x1c-\x1f]";

pub(crate) fn space(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

// Python's `[^\W_]+`: runs of letters and numbers (str.isalnum).
static WORD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[\p{L}\p{N}]+").unwrap());
static CJK_NOISE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:咳+|咳嗽|阿嚏|啊嚏)$").unwrap());
// An utterance that is only hesitation ("嗯。", "Um, uh.") is noise; inside a
// sentence it stays for clean-up.
static HESITATION: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:[呃嗯额]+|u+h+m*|u+m+|a+h+|e+r+m*|h+m+|m{2,})$").unwrap());
static SOUND_TAG: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(&format!(
        r"[(\[（【]{SPACE}*([^()\[\]（）【】]{{1,40}}?){SPACE}*[)\]）】]"
    ))
    .unwrap()
});
static CLAUSE_END: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[.!?。！？,，;；、]+").unwrap());
static SPACES: LazyLock<Regex> = LazyLock::new(|| Regex::new(&format!("{SPACE}{{2,}}")).unwrap());

// A clause made only of these is dropped ("Cough. Book a room." -> "Book a
// room."); "I have a cough" is kept. "coff", "cuff", "calf": how Qwen3-ASR
// writes a cough.
const NOISE_WORDS: &[&str] = &[
    "cough", "coughs", "coughing", "coff", "koff", "cuff", "calf", "sneeze", "sneezes", "sneezing",
    "achoo", "ahem",
];
// Inside brackets more words mark a sound, not speech: "(clears throat)".
const TAG_WORDS: &[&str] = &[
    "clears",
    "clearing",
    "throat",
    "laughs",
    "laughing",
    "laughter",
    "sighs",
    "sniffs",
    "noise",
    "inaudible",
    "silence",
    "咳",
    "咳嗽",
    "笑",
    "笑声",
    "掌声",
    "噪音",
    "清嗓子",
];

/// Python's str.casefold: lowercase, except where Unicode folds otherwise
/// ("ﬀ" -> "ff", "ẖ" -> "h" and a mark), from Python's own table.
pub(crate) fn casefold(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match EXCEPTIONS.binary_search_by_key(&c, |&(from, _)| from) {
            Ok(i) => out.push_str(EXCEPTIONS[i].1),
            Err(_) => out.extend(c.to_lowercase()),
        }
    }
    out
}

fn noise_only(chunk: &str, tag: bool) -> bool {
    let folded = casefold(chunk);
    let mut words = WORD.find_iter(&folded).map(|m| m.as_str()).peekable();
    words.peek().is_some()
        && words.all(|w| {
            NOISE_WORDS.contains(&w) || (tag && TAG_WORDS.contains(&w)) || CJK_NOISE.is_match(w)
        })
}

// Letters that gained a capital in Unicode 16, which Rust's std has; the
// app's Python (3.12, Unicode 15.0) leaves them as they are. Found by
// `noise_removal_matches_python_everywhere`.
pub(crate) const UNCASED_IN_PYTHON: &[char] = &['ƛ', 'ɤ', 'ɷ', 'ɼ', 'ꟓ', 'ꟕ', 'ꭋ', 'ꭌ'];

/// `raw` without cough and sneeze clauses or sound tags; empty when that is
/// all it was, or only hesitation.
pub fn without_noise(raw: &str) -> String {
    let folded = casefold(raw);
    if WORD.find_iter(&folded).all(|m| {
        let w = m.as_str();
        NOISE_WORDS.contains(&w) || CJK_NOISE.is_match(w) || HESITATION.is_match(w)
    }) {
        return String::new();
    }
    let text = SOUND_TAG.replace_all(raw, |c: &Captures| {
        if noise_only(&c[1], true) {
            " ".to_owned()
        } else {
            c[0].to_owned()
        }
    });
    // Each clause with the punctuation after it; one made only of noise goes.
    let mut kept = String::new();
    let mut from = 0;
    for end in CLAUSE_END
        .find_iter(&text)
        .map(|m| (m.start(), m.end()))
        .chain([(text.len(), text.len())])
    {
        if !noise_only(&text[from..end.0], false) {
            kept.push_str(&text[from..end.1]);
        }
        from = end.1;
    }
    let kept = SPACES.replace_all(&kept, " ");
    let mut kept = kept
        .trim_matches(space)
        .trim_start_matches(|c| ".,;!?。，；、！？ ".contains(c))
        .to_owned();
    // The last clause was dropped: end as the raw text ended.
    if kept.ends_with(|c| ",，、;；".contains(c)) {
        kept.pop();
        if let Some(c) = raw
            .trim_end_matches(space)
            .chars()
            .next_back()
            .filter(|&c| ".!?。！？".contains(c))
        {
            kept.push(c);
        }
    }
    if raw.chars().next().is_some_and(char::is_uppercase)
        && let Some(first) = kept.chars().next()
        && !UNCASED_IN_PYTHON.contains(&first)
    {
        let upper: String = first.to_uppercase().collect();
        kept.replace_range(..first.len_utf8(), &upper);
    }
    kept
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn check(cases: &Value) {
        let wrong: Vec<_> = cases
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|case| {
                let raw = case["raw"].as_str().unwrap();
                let ours = without_noise(raw);
                (ours != case["kept"].as_str().unwrap())
                    .then(|| format!("{raw:?} -> {ours:?}, Python {}", case["kept"]))
            })
            .collect();
        let shown: Vec<_> = wrong.iter().take(50).cloned().collect();
        assert!(
            wrong.is_empty(),
            "{} of {}:\n{}",
            wrong.len(),
            cases.as_array().unwrap().len(),
            shown.join("\n")
        );
    }

    #[test]
    fn noise_removal_matches_python() {
        check(&serde_json::from_str(include_str!("../tests/fixtures/noise-parity.json")).unwrap());
    }

    // Every assigned code point, alone and beside noise: written by
    // `noise_parity.py --full PATH`, too large to keep in the repository.
    #[test]
    #[ignore]
    fn noise_removal_matches_python_everywhere() {
        let path = std::env::var("NOISE_PARITY_FULL").expect("NOISE_PARITY_FULL");
        let cases: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
        check(&cases);
    }
}
