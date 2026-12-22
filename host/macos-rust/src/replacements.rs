use serde_json::Value;
use std::cmp::Reverse;

const MAX_TEXT_BYTES: usize = 32 * 1024;

pub struct Replacements {
    rules: Vec<Rule>,
    /// What each entry writes, in the request's order.
    writes: Vec<String>,
}

struct Rule {
    key: Vec<char>,
    write: String,
    whole_words: bool,
}

impl Replacements {
    pub fn parse(entries: Option<&Value>) -> Option<Self> {
        let Some(entries) = entries else {
            return Some(Self {
                rules: Vec::new(),
                writes: Vec::new(),
            });
        };
        let entries = entries.as_array().filter(|a| a.len() <= 500)?;
        let mut rules = Vec::with_capacity(entries.len());
        let mut writes = Vec::with_capacity(entries.len());
        for entry in entries {
            if entry.as_object()?.len() != 2 {
                return None;
            }
            let say = entry["say"].as_str()?;
            let write = entry["write"].as_str()?;
            if !(1..=100).contains(&say.chars().count())
                || !(1..=2000).contains(&write.chars().count())
            {
                return None;
            }
            let key: Vec<char> = say
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
                .chars()
                .collect();
            if key.is_empty() {
                return None;
            }
            let whole_words = !key.iter().any(|c| {
                matches!(c,
                '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{9fff}' | '\u{ac00}'..='\u{d7af}')
            });
            writes.push(write.to_owned());
            rules.push(Rule {
                key,
                write: write.into(),
                whole_words,
            });
        }
        // Stable sorting keeps the first declaration for equivalent keys.
        rules.sort_by_key(|rule| Reverse(rule.key.len()));
        Some(Self { rules, writes })
    }

    /// What the replacements wrote into `text` that translation must keep
    /// as it is, such as an address: Python's `kept`, each write found in
    /// `text` and at most 100 characters, in the request's order.
    pub fn kept<'a>(&'a self, text: &str) -> Vec<&'a str> {
        self.writes
            .iter()
            .filter(|w| w.chars().count() <= 100 && text.contains(w.as_str()))
            .map(String::as_str)
            .collect()
    }

    // Keep summary matching inside the shared ASCII/Han subset. In
    // particular, Python normalizes hyphens again during table lookup.
    pub fn supported_for_summary(&self) -> bool {
        self.rules.iter().all(|rule| {
            rule.key
                .iter()
                .all(|&c| c.is_ascii_alphanumeric() || c == ' ' || ('一'..='鿿').contains(&c))
        })
    }

    pub fn apply(&self, raw: &str) -> Option<String> {
        let mut text = String::with_capacity(raw.len());
        let mut rest = raw;
        let mut previous_word = false;
        while let Some(first) = rest.chars().next() {
            let found = self
                .rules
                .iter()
                .find_map(|rule| rule.match_prefix(rest, previous_word).map(|n| (rule, n)));
            let used = if let Some((rule, n)) = found {
                let out = &rule.write;
                let initial = out.chars().next()?;
                if first.is_uppercase() && initial.is_lowercase() && out.contains(' ') {
                    text.extend(initial.to_uppercase());
                    text.push_str(&out[initial.len_utf8()..]);
                } else {
                    text.push_str(out);
                }
                n
            } else {
                text.push(first);
                first.len_utf8()
            };
            if text.len() > MAX_TEXT_BYTES {
                return None;
            }
            // Boundaries and subsequent matches always refer to the original.
            previous_word = rest[..used].ends_with(word);
            rest = &rest[used..];
        }
        Some(text)
    }
}

fn word(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

impl Rule {
    fn match_prefix(&self, input: &str, previous_word: bool) -> Option<usize> {
        if self.whole_words && previous_word {
            return None;
        }
        let mut rest = input;
        for &key in &self.key {
            if key == ' ' {
                let tail = rest.trim_start_matches(|c: char| c.is_whitespace() || c == '-');
                if tail.len() == rest.len() {
                    return None;
                }
                rest = tail;
            } else {
                let actual = rest.chars().next()?;
                if actual != key && !actual.to_lowercase().eq(key.to_lowercase()) {
                    return None;
                }
                rest = &rest[actual.len_utf8()..];
            }
        }
        if self.whole_words && rest.starts_with(word) {
            return None;
        }
        Some(input.len() - rest.len())
    }
}

#[cfg(test)]
mod kept_tests {
    use super::Replacements;
    use serde_json::json;

    #[test]
    fn kept_lists_short_writes_found_in_the_text_in_request_order() {
        let long = "x".repeat(101);
        let entries = json!([
            {"say":"zip","write":"94105"},
            {"say":"my email","write":"sam@example.com"},
            {"say":"sig","write":long},
            {"say":"unused","write":"never"}
        ]);
        let r = Replacements::parse(Some(&entries)).unwrap();
        let text = r.apply(&format!("mail my email at zip {long}")).unwrap();
        assert_eq!(r.kept(&text), ["94105", "sam@example.com"]);
        assert!(r.kept("nothing").is_empty());
    }
}
