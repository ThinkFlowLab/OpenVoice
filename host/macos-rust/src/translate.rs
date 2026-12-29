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

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Target {
    Fixed(&'static str),
    Pair {
        first: &'static str,
        second: &'static str,
    },
}

#[derive(Debug)]
pub(crate) enum PairError {
    Invalid,
    Unsupported,
}

impl Target {
    pub(crate) fn parse(
        output: Option<&serde_json::Value>,
        pair: Option<&serde_json::Value>,
    ) -> Result<Self, PairError> {
        match (output, pair) {
            (Some(value), None) => Ok(Self::Fixed(language_code(value)?)),
            (None, Some(value)) => {
                let Some([first, second]) = value.as_array().map(Vec::as_slice) else {
                    return Err(PairError::Invalid);
                };
                let first = language_code(first)?;
                let second = language_code(second)?;
                if first == second {
                    return Err(PairError::Unsupported);
                }
                Ok(Self::Pair { first, second })
            }
            _ => Err(PairError::Unsupported),
        }
    }

    pub(crate) fn resolve(self, source: &str, language: &str) -> &'static str {
        let (first, second) = match self {
            Self::Fixed(code) => return code,
            Self::Pair { first, second } => (first, second),
        };
        let spoken = crate::context::translation_language(source, language, [first, second]);
        // The first language is also the fallback for unknown or unrelated speech.
        if spoken == first { second } else { first }
    }
}

fn language_code(value: &serde_json::Value) -> Result<&'static str, PairError> {
    let tag = value.as_str().ok_or(PairError::Invalid)?;
    if !tag.is_empty() && !crate::context::valid_language(tag) {
        return Err(PairError::Invalid);
    }
    LANGUAGES
        .iter()
        .find(|(code, _)| *code == tag)
        .map(|(code, _)| *code)
        .ok_or(PairError::Unsupported)
}

pub(crate) fn code_for_name(name: &str) -> Option<&'static str> {
    LANGUAGES
        .iter()
        .find(|(_, label)| label.eq_ignore_ascii_case(name))
        .map(|(code, _)| *code)
}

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
    !candidate.trim_matches(crate::noise::space).is_empty()
        && candidate.chars().count() <= 4 * source.chars().count() + 40
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn fixture() -> Value {
        serde_json::from_str(include_str!("../tests/fixtures/polish-parity.json")).unwrap()
    }

    #[test]
    fn every_pair_resolves_in_both_directions() {
        for &(first, _) in LANGUAGES {
            for &(second, _) in LANGUAGES {
                if first == second {
                    continue;
                }
                let pair = serde_json::json!([first, second]);
                let target = Target::parse(None, Some(&pair)).unwrap();
                assert_eq!(target.resolve("test", first), second);
                assert_eq!(target.resolve("test", second), first);
                assert_eq!(target.resolve("123", "auto"), first);
                assert_eq!(target.resolve("test", "und"), first);
            }
        }
    }

    #[test]
    fn pair_direction() {
        let pair = Target::Pair {
            first: "en",
            second: "zh",
        };
        assert_eq!(pair.resolve("Hello world", "en"), "zh");
        assert_eq!(pair.resolve("你好", "zh"), "en");
        assert_eq!(pair.resolve("你好 OK yes", "en"), "en");
        assert_eq!(pair.resolve("Please send it to me 文件", "zh"), "zh");
        assert_eq!(
            pair.resolve("请把这份文件发给我 by email, merci", "auto"),
            "en"
        );
        assert_eq!(pair.resolve("Bonjour", "fr"), "en");
        assert_eq!(pair.resolve("你好 bonjour", "fr"), "en");
        let other = Target::Pair {
            first: "zh",
            second: "en",
        };
        assert_eq!(other.resolve("Hello world", "auto"), "zh");
        assert_eq!(other.resolve("Send the 文件 now", "auto"), "zh");
        assert_eq!(other.resolve("请发文件 now", "auto"), "en");
        assert_eq!(other.resolve("Please send it to me 文件", "auto"), "zh");
        assert_eq!(Target::Fixed("fr").resolve("你好", "zh"), "fr");
        let french = Target::Pair {
            first: "fr",
            second: "en",
        };
        assert_eq!(french.resolve("你好 OK", "en"), "fr");
        assert_eq!(french.resolve("你好 OK", "zh"), "fr");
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
