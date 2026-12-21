// Translate mode as the Python host does it (host/sessions/prompts and
// app.py's `translate`), checked against it in tests/fixtures/polish-parity.json.

/// The model name sent to the contract runner's stubs; `--app` sends the configured one.
pub const MODEL: &str = "experimental-mt-stub";

/// Python's `prompts.LANGUAGES`: Hy-MT2's documented targets, by name, so
/// any chat model can follow the prompt too. Sorted by code, as Python's
/// capabilities list them.
pub const LANGUAGES: &[(&str, &str)] = &[
    ("ar", "Arabic"),
    ("bn", "Bengali"),
    ("cs", "Czech"),
    ("de", "German"),
    ("en", "English"),
    ("es", "Spanish"),
    ("fa", "Persian"),
    ("fr", "French"),
    ("gu", "Gujarati"),
    ("he", "Hebrew"),
    ("hi", "Hindi"),
    ("id", "Indonesian"),
    ("it", "Italian"),
    ("ja", "Japanese"),
    ("km", "Khmer"),
    ("ko", "Korean"),
    ("mr", "Marathi"),
    ("ms", "Malay"),
    ("my", "Burmese"),
    ("nl", "Dutch"),
    ("pl", "Polish"),
    ("pt", "Portuguese"),
    ("ru", "Russian"),
    ("ta", "Tamil"),
    ("te", "Telugu"),
    ("th", "Thai"),
    ("tl", "Filipino"),
    ("tr", "Turkish"),
    ("uk", "Ukrainian"),
    ("ur", "Urdu"),
    ("vi", "Vietnamese"),
    ("yue", "Cantonese"),
    ("zh", "Simplified Chinese"),
    ("zh-Hans", "Simplified Chinese"),
    ("zh-Hant", "Traditional Chinese"),
];

/// The language's name, for a supported target code.
pub fn name(target: &str) -> Option<&'static str> {
    LANGUAGES
        .iter()
        .find(|(code, _)| *code == target)
        .map(|(_, name)| *name)
}

/// Python's `prompts.translation`: Hy-MT2's documented English prompts,
/// the terminology variant when there are terms ("X translates to X"
/// lines), and no system prompt.
pub fn messages(source: &str, language: &str, terms: &str) -> serde_json::Value {
    let content = if terms.is_empty() {
        format!(
            "Translate the following text into {language}. Note that you should only output the translated result without any additional explanation:\n\n{source}"
        )
    } else {
        format!(
            "Reference the following translations:\n{terms}\n\nTranslate the following text into {language}. Note that you must ONLY output the translated result without any additional explanation:\n\n{source}"
        )
    };
    serde_json::json!([{"role": "user", "content": content}])
}

/// Python's `prompts.translated`: not empty, and not a runaway; length
/// varies too much across scripts for a tighter check.
pub fn translated(source: &str, candidate: &str) -> bool {
    !candidate.trim().is_empty() && candidate.chars().count() <= 4 * source.chars().count() + 40
}

// Python unfill also matches elongated forms such as "uhhh" and "ermm".
pub(crate) fn filler(word: &str) -> bool {
    let run = |s: &str, c: char| !s.is_empty() && s.chars().all(|b| b == c);
    let u = word.trim_start_matches('u');
    let e = word.trim_start_matches('e');
    (u.len() < word.len() && (run(u, 'm') || run(u.trim_end_matches('m'), 'h')))
        || (e.len() < word.len() && run(e.trim_end_matches('m'), 'r'))
        || (word.starts_with('a') && run(word.trim_start_matches('a'), 'h'))
        || (word.starts_with('h') && run(word.trim_start_matches('h'), 'm'))
        || (word.len() >= 2 && run(word, 'm'))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn fixture() -> Value {
        serde_json::from_str(include_str!("../tests/fixtures/polish-parity.json")).unwrap()
    }

    #[test]
    fn targets_and_prompts_match_python() {
        let f = fixture();
        let codes: Vec<&str> = LANGUAGES.iter().map(|(c, _)| *c).collect();
        assert_eq!(serde_json::json!(codes), f["languages"]);
        for case in f["translation"].as_array().unwrap() {
            let terms: Vec<String> = case["terms"]
                .as_array()
                .unwrap()
                .iter()
                .filter_map(|t| t.as_str().filter(|t| !t.is_empty()))
                .map(|t| format!("{t} translates to {t}"))
                .collect();
            let target = case["target"].as_str().unwrap();
            assert_eq!(
                messages(
                    case["text"].as_str().unwrap(),
                    name(target).unwrap(),
                    &terms.join("\n")
                ),
                case["messages"],
                "{target}"
            );
        }
    }

    #[test]
    fn unfill_matches_python() {
        let wrong: Vec<String> = fixture()["unfill"]
            .as_array()
            .unwrap()
            .iter()
            .filter_map(|c| {
                let (text, expected) = (c["text"].as_str().unwrap(), &c["unfill"]);
                let ours = crate::summary::unfill(text);
                (*expected != ours)
                    .then(|| format!("unfill({text:?}) = {ours:?}, Python {expected}"))
            })
            .collect();
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }
}
