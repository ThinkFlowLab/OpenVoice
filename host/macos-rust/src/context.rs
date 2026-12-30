// `DictateOptions.context` (where the text goes), `history` and `language`,
// checked as Python's strict models check them, and what this host does
// with them.
use serde_json::{Map, Value};
use std::sync::OnceLock;

/// The polish style a request without `style` gets (Python's
/// `prompts.style_for`, without the user's OPENVOICE_STYLES file).
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Style {
    /// Terminals, code and search fields: no model, no added capital or
    /// full stop.
    Literal,
    Neutral,
    /// Chat apps.
    Casual,
    /// Mail.
    Formal,
}

impl Style {
    /// The style the clean-up model is told (Python's flow sets it only
    /// when it differs from the default, neutral).
    pub fn hint(self) -> Option<&'static str> {
        match self {
            Self::Casual => Some("casual"),
            Self::Formal => Some("formal"),
            Self::Literal | Self::Neutral => None,
        }
    }
}

#[derive(Default)]
pub struct Context {
    app_id: String,
    field_kind: String,
    /// Respond mode: the text the request is about.
    pub selected_text: String,
}

fn text(fields: &Map<String, Value>, key: &str, max: usize) -> Option<String> {
    match fields.get(key) {
        None => Some(String::new()),
        Some(v) => v
            .as_str()
            .filter(|s| s.chars().count() <= max)
            .map(str::to_owned),
    }
}

impl Context {
    /// `None` for anything Python's `Context` refuses.
    pub fn parse(given: Option<&Value>) -> Option<Self> {
        let Some(given) = given else {
            return Some(Self::default());
        };
        let fields = given.as_object()?;
        if fields.keys().any(|k| {
            !matches!(
                k.as_str(),
                "app_id" | "app_name" | "field_kind" | "text_before" | "selected_text" | "url_host"
            )
        }) {
            return None;
        }
        let app_id = text(fields, "app_id", usize::MAX)?;
        text(fields, "app_name", usize::MAX)?;
        text(fields, "text_before", 2000)?;
        let selected_text = text(fields, "selected_text", 8000)?;
        let host = text(fields, "url_host", usize::MAX)?;
        if host
            .chars()
            .any(|c| "/?#@".contains(c) || c.is_whitespace())
        {
            return None;
        }
        let field_kind = match fields.get("field_kind") {
            None => "other".to_owned(),
            Some(kind) => kind
                .as_str()
                .filter(|k| {
                    matches!(
                        *k,
                        "chat" | "email" | "document" | "code" | "search" | "terminal" | "other"
                    )
                })?
                .to_owned(),
        };
        Some(Self {
            app_id,
            field_kind,
            selected_text,
        })
    }

    /// The field kind, else the app's kind in Python's apps.json, else
    /// "other"; then Python's KIND_STYLES.
    pub fn style(&self) -> Style {
        let kind = if self.field_kind != "other" {
            Some(self.field_kind.as_str())
        } else {
            app_kind(&self.app_id)
        };
        // Python's KIND_STYLES.
        match kind {
            Some("search" | "code" | "terminal") => Style::Literal,
            Some("chat") => Style::Casual,
            Some("email") => Style::Formal,
            _ => Style::Neutral,
        }
    }
}

/// The kind for a bundle id: an exact entry first, then an entry ending in
/// "." as a prefix, in the file's order, as Python's `by_app`.
fn app_kind(app_id: &str) -> Option<&'static str> {
    static TABLE: OnceLock<Vec<(String, &'static str)>> = OnceLock::new();
    if app_id.is_empty() {
        return None;
    }
    let table = TABLE.get_or_init(|| {
        let kinds: Value = serde_json::from_str(include_str!("../../sessions/prompts/apps.json"))
            .expect("apps.json is valid JSON");
        let mut rows = Vec::new();
        for (kind, apps) in kinds.as_object().expect("apps.json maps kinds to apps") {
            let kind: &'static str = match kind.as_str() {
                "chat" => "chat",
                "email" => "email",
                "document" => "document",
                "code" => "code",
                "search" => "search",
                "terminal" => "terminal",
                _ => "other",
            };
            for app in apps.as_array().expect("a list of bundle ids") {
                rows.push((app.as_str().expect("a bundle id").to_owned(), kind));
            }
        }
        rows
    });
    table
        .iter()
        .find(|(app, _)| app == app_id)
        .or_else(|| {
            table
                .iter()
                .find(|(app, _)| app.ends_with('.') && app_id.starts_with(app.as_str()))
        })
        .map(|(_, kind)| *kind)
}

/// Python's `history`: at most 20 `{role, content}` turns. Only respond
/// mode reads it; other modes accept and ignore it, as Python does.
pub fn valid_history(given: Option<&Value>) -> bool {
    let Some(given) = given else {
        return true;
    };
    given.as_array().is_some_and(|turns| {
        turns.len() <= 20
            && turns.iter().all(|turn| {
                turn.as_object().is_some_and(|t| {
                    t.len() == 2
                        && (t.get("role") == Some(&"user".into())
                            || t.get("role") == Some(&"assistant".into()))
                        && t.get("content")
                            .and_then(Value::as_str)
                            .is_some_and(|c| c.chars().count() <= 8000)
                })
            })
    })
}

/// The turns of a history `valid_history` accepted.
pub fn history(given: Option<&Value>) -> Vec<crate::respond::Turn> {
    given
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|turn| {
            Some(crate::respond::Turn {
                user: turn["role"] == "user",
                content: turn["content"].as_str()?.to_owned(),
            })
        })
        .collect()
}

/// Python's language pattern: `^[a-zA-Z]{2,8}(-[a-zA-Z0-9]{1,8})*$`.
pub fn valid_language(tag: &str) -> bool {
    let mut parts = tag.split('-');
    let first = parts.next().unwrap_or_default();
    (2..=8).contains(&first.len())
        && first.bytes().all(|b| b.is_ascii_alphabetic())
        && parts.all(|p| (1..=8).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_alphanumeric()))
}

fn han(c: char) -> bool {
    ('\u{4e00}'..='\u{9fff}').contains(&c)
}

const ENGLISH: &[&str] = &[
    "the", "and", "or", "but", "to", "of", "on", "at", "for", "with", "from", "are", "were", "be",
    "been", "it", "its", "this", "that", "these", "those", "i", "you", "we", "they", "he", "she",
    "my", "your", "our", "me", "us", "do", "does", "did", "not", "can", "would", "should", "have",
    "has", "had", "if", "what", "when", "where", "how", "please", "just", "there", "here",
];

fn script_counts(text: &str) -> (usize, usize) {
    let han_count = text.chars().filter(|&c| han(c)).count();
    let latin_runs = text
        .split(|c: char| !c.is_ascii_alphabetic())
        .filter(|s| !s.is_empty())
        .count();
    (han_count, latin_runs)
}

/// "zh" or "en" when the transcript shows it, as Python's
/// `prompts.spoken_language`, for a recognizer that names no language.
pub fn spoken_language(text: &str) -> Option<&'static str> {
    language_from_counts(text, script_counts(text))
}

/// The pair and source are language families here, so all Chinese scripts
/// share the mixed English and Chinese rule. Keep a label outside the pair.
pub(crate) fn translation_language<'a>(text: &str, language: &'a str, pair: [&str; 2]) -> &'a str {
    if language == "auto" {
        return spoken_language(text).unwrap_or("auto");
    }
    if matches!(pair, ["en", "zh"] | ["zh", "en"]) && pair.contains(&language) {
        let counts @ (han, latin) = script_counts(text);
        if han > 0 && latin > 0 {
            return language_from_counts(text, counts).unwrap_or("auto");
        }
    }
    language
}

fn language_from_counts(
    text: &str,
    (han_count, latin_runs): (usize, usize),
) -> Option<&'static str> {
    if han_count > 0 && han_count >= latin_runs {
        return Some("zh");
    }
    if text.chars().any(|c| ('\u{c0}'..='\u{24f}').contains(&c)) {
        return None;
    }
    let lower = text.to_lowercase();
    let words: Vec<&str> = lower
        .split(|c: char| !(c.is_ascii_lowercase() || c == '\''))
        .filter(|s| !s.is_empty())
        .collect();
    let hits = words.iter().filter(|w| ENGLISH.contains(w)).count();
    (hits as f64 >= 3f64.max(words.len() as f64 / 5.0)).then_some("en")
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn style(v: Value) -> Option<Style> {
        Context::parse(Some(&v)).map(|c| c.style())
    }

    #[test]
    fn context_is_checked_and_picks_the_style() {
        assert_eq!(Context::parse(None).unwrap().style(), Style::Neutral);
        assert_eq!(style(json!({})), Some(Style::Neutral));
        assert_eq!(
            style(json!({"app_id":"com.tinyspeck.slackmacgap"})),
            Some(Style::Casual)
        );
        assert_eq!(
            style(json!({"app_id":"x","field_kind":"document"})),
            Some(Style::Neutral)
        );
        assert_eq!(
            style(json!({"app_id":"com.apple.Terminal"})),
            Some(Style::Literal)
        );
        assert_eq!(
            style(json!({"app_id":"com.jetbrains.pycharm"})),
            Some(Style::Literal)
        );
        assert_eq!(
            style(json!({"app_id":"com.apple.mail"})),
            Some(Style::Formal)
        );
        assert_eq!(
            style(json!({"app_id":"com.example.x","field_kind":"search"})),
            Some(Style::Literal)
        );
        // The field kind wins over the app.
        assert_eq!(
            style(json!({"app_id":"com.apple.Terminal","field_kind":"chat"})),
            Some(Style::Casual)
        );
        for bad in [
            json!(null),
            json!([]),
            json!({"app_id":1}),
            json!({"field_kind":"notes"}),
            json!({"window":"x"}),
            json!({"text_before":"x".repeat(2001)}),
            json!({"selected_text":"x".repeat(8001)}),
            json!({"url_host":"a/b"}),
            json!({"url_host":"user@host"}),
        ] {
            assert!(Context::parse(Some(&bad)).is_none(), "{bad}");
        }
        assert!(
            Context::parse(Some(
                &json!({"url_host":"example.com:8080","app_name":"Mail"})
            ))
            .is_some()
        );
    }

    #[test]
    fn history_and_language_follow_python() {
        assert!(valid_history(None));
        assert!(valid_history(Some(
            &json!([{"role":"user","content":"hi"},{"role":"assistant","content":""}])
        )));
        for bad in [
            json!(null),
            json!([{"role":"system","content":"x"}]),
            json!([{"role":"user"}]),
            json!([{"role":"user","content":"x","extra":1}]),
            json!([{"role":"user","content":"x".repeat(8001)}]),
            json!(vec![json!({"role":"user","content":""}); 21]),
        ] {
            assert!(!valid_history(Some(&bad)), "{bad}");
        }
        for good in ["auto", "en", "zh", "zh-Hans", "en-US", "yue"] {
            assert!(valid_language(good), "{good}");
        }
        for bad in ["", "e", "englishes", "en_US", "en-", "1a", "en-123456789"] {
            assert!(!valid_language(bad), "{bad}");
        }
    }

    #[test]
    fn spoken_language_reads_english_and_chinese() {
        assert_eq!(spoken_language("我们今天开会"), Some("zh"));
        assert_eq!(spoken_language("用 Qwen3 开会"), Some("zh"));
        assert_eq!(
            spoken_language("Can you send me the file when it is ready"),
            Some("en")
        );
        assert_eq!(spoken_language("Hello world"), None);
        assert_eq!(
            spoken_language("er kommt morgen und bringt den Kuchen"),
            None
        );
        assert_eq!(spoken_language("the café is where we are"), None);
    }
}
