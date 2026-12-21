// A single target keeps the accepted language, prompt and capabilities aligned.
pub const TARGET: &str = "fr";
/// The model name sent to the contract runner's stubs; `--app` sends the configured one.
pub const MODEL: &str = "experimental-mt-stub";

/// `terms`: "X translates to X" lines from the dictionary, which select
/// Hy-MT2's terminology prompt, as Python's `prompts.translation`.
pub fn request(source: &str, model: &str, terms: &str) -> String {
    let prompt = if terms.is_empty() {
        format!(
            "Translate the following text into French. Note that you should only output the translated result without any additional explanation:\n\n{source}"
        )
    } else {
        format!(
            "Reference the following translations:\n{terms}\n\nTranslate the following text into French. Note that you must ONLY output the translated result without any additional explanation:\n\n{source}"
        )
    };
    serde_json::json!({
        "model": model, "temperature": 0,
        "max_tokens": 2 * source.chars().count() + 64,
        "messages": [{"role":"user","content":prompt}]
    })
    .to_string()
}

// Python unfill also matches elongated forms such as "uhhh" and "ermm".
// Recognize them for refusal, without deleting them from the source.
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

// Return a view for the MT request only. Neither the transcript nor the
// fallback may be replaced by this prepared string.
pub fn source<'a>(raw: &'a str, language: &str, clean_up: bool) -> Option<&'a str> {
    if raw.len() > 4096 || language != "en" || raw.trim().is_empty() {
        return None;
    }
    if !clean_up {
        return Some(raw);
    }

    if !raw.is_ascii() {
        return None;
    }
    let source = match raw.split_once(' ') {
        Some((first, rest))
            if matches!(
                first
                    .strip_suffix(',')
                    .unwrap_or(first)
                    .to_ascii_lowercase()
                    .as_str(),
                "um" | "uh" | "ah" | "er" | "erm" | "hmm"
            ) =>
        {
            rest
        }
        _ => raw,
    };
    // Accept only the part of Python unfill for which the remaining text
    // needs no further whitespace or punctuation normalization.
    if source.starts_with([' ', '.', ','])
        || source.ends_with([' ', ','])
        || source.bytes().any(|b| b.is_ascii_control())
        || source
            .as_bytes()
            .windows(2)
            .any(|p| matches!(p, [b' ', b' ' | b',' | b'.' | b'!' | b'?']))
    {
        return None;
    }
    // No correction worker in this slice. Decline inputs needing additional
    // preparation rather than make an implicit second model call.
    let lower = source.to_ascii_lowercase();
    let words: Vec<_> = lower
        .split(|c: char| !c.is_alphanumeric() && c != '_')
        .filter(|s| !s.is_empty())
        .collect();
    if words.is_empty()
        || words.iter().any(|w| {
            filler(w)
                || matches!(
                    *w,
                    "no" | "nope" | "not" | "sorry" | "actually" | "wait" | "rather" | "instead"
                )
        })
        || words.windows(2).any(|pair| {
            matches!(
                pair,
                ["i", "mean"] | ["make", "it" | "that"] | ["scratch" | "change", "that"]
            )
        })
    {
        return None;
    }
    Some(source)
}
