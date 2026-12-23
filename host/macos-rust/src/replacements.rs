//! The user's replacements, as Python's `prompts.replaced`: each `say`,
//! its spaces joined and casefolded, becomes a regex alternative, longest
//! first, matched with re.I in any case, with spaces or hyphens between its
//! words and on whole words (except in Chinese, Japanese or Korean). What a
//! match writes is looked up again by the matched text, its spaces and
//! hyphens made one space and casefolded: where that finds no entry (a
//! hyphenated `say`, "ß" written for "ss"), Python leaves the text as heard,
//! and so does this.

use crate::{noise, sre_case, summary::numbers::word_char};
use serde_json::Value;
use std::collections::HashMap;

pub struct Replacements {
    /// Python's alternatives: each key's words, longest key first.
    rules: Vec<Rule>,
    /// Each key and what its first entry writes.
    table: HashMap<String, String>,
    /// What each entry writes, in the request's order.
    writes: Vec<String>,
}

struct Rule {
    words: Vec<Vec<char>>,
    whole_words: bool,
}

impl Replacements {
    pub fn parse(entries: Option<&Value>) -> Option<Self> {
        let mut replacements = Self {
            rules: Vec::new(),
            table: HashMap::new(),
            writes: Vec::new(),
        };
        let Some(entries) = entries else {
            return Some(replacements);
        };
        let entries = entries.as_array().filter(|a| a.len() <= 500)?;
        let mut keys = Vec::new();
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
            replacements.writes.push(write.to_owned());
            // As Python: `" ".join(say.split()).casefold()`; a `say` of
            // only spaces is valid and replaces nothing.
            let key = noise::casefold(
                &say.split(noise::space)
                    .filter(|w| !w.is_empty())
                    .collect::<Vec<_>>()
                    .join(" "),
            );
            if !key.is_empty() && !replacements.table.contains_key(&key) {
                replacements.table.insert(key.clone(), write.to_owned());
                keys.push(key);
            }
        }
        // Stable: keys of one length keep the request's order.
        keys.sort_by_key(|key| std::cmp::Reverse(key.chars().count()));
        replacements.rules = keys
            .iter()
            .map(|key| Rule {
                words: key.split(' ').map(|w| w.chars().collect()).collect(),
                whole_words: !key.chars().any(cjk),
            })
            .collect();
        Some(replacements)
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

    /// Python's `re.sub`: at each place, the first alternative that
    /// matches; the text after a match is searched next, and the
    /// boundaries look at the text as heard.
    pub fn apply(&self, raw: &str) -> String {
        if raw.is_empty() || self.rules.is_empty() {
            return raw.to_owned();
        }
        let text: Vec<char> = raw.chars().collect();
        let mut out = String::with_capacity(raw.len());
        let mut at = 0;
        while at < text.len() {
            let end = self.rules.iter().find_map(|rule| rule.matches(&text, at));
            match end {
                Some(end) => {
                    self.write(&text[at..end], &mut out);
                    at = end;
                }
                None => {
                    out.push(text[at]);
                    at += 1;
                }
            }
        }
        out
    }

    fn write(&self, said: &[char], out: &mut String) {
        let said: String = said.iter().collect();
        let mut spoken = String::with_capacity(said.len());
        let mut gap = false;
        for c in said.chars() {
            if separator(c) {
                if !gap {
                    spoken.push(' ');
                }
                gap = true;
            } else {
                spoken.push(c);
                gap = false;
            }
        }
        let Some(write) = self.table.get(&noise::casefold(&spoken)) else {
            out.push_str(&said);
            return;
        };
        // As Python: a phrase written at a capitalised place starts with a
        // capital ("Btw" -> "By the way"), never a single token.
        let mut chars = write.chars();
        match (said.chars().next(), chars.next()) {
            (Some(first), Some(initial))
                if within(sre_case::UPPER, first)
                    && within(sre_case::LOWERCASE, initial)
                    && write.contains(' ') =>
            {
                out.extend(upper(initial));
                out.push_str(chars.as_str());
            }
            _ => out.push_str(write),
        }
    }
}

impl Rule {
    /// The end of this alternative's match at `at`, if any: `[\s-]+`
    /// between words gives back what the next word needs, as a regex does.
    fn matches(&self, text: &[char], at: usize) -> Option<usize> {
        if self.whole_words && at > 0 && word_char(text[at - 1]) {
            return None;
        }
        self.word(0, text, at)
    }

    fn word(&self, i: usize, text: &[char], at: usize) -> Option<usize> {
        let word = &self.words[i];
        let end = at + word.len();
        if end > text.len()
            || !word
                .iter()
                .zip(&text[at..end])
                .all(|(&k, &c)| same_letter(k, c))
        {
            return None;
        }
        if i + 1 == self.words.len() {
            if self.whole_words && text.get(end).is_some_and(|&c| word_char(c)) {
                return None;
            }
            return Some(end);
        }
        let run = text[end..].iter().take_while(|&&c| separator(c)).count();
        (1..=run)
            .rev()
            .find_map(|n| self.word(i + 1, text, end + n))
    }
}

/// Python's `str.upper` of one character: the eight letters that gained a
/// capital in Unicode 16 have none in the app's Python.
fn upper(c: char) -> impl Iterator<Item = char> {
    let keep = noise::UNCASED_IN_PYTHON.contains(&c);
    c.to_uppercase().map(move |u| if keep { c } else { u })
}

/// Python's `[\s-]`.
fn separator(c: char) -> bool {
    noise::space(c) || c == '-'
}

/// Python's `CJK`: no word boundaries in these scripts.
fn cjk(c: char) -> bool {
    matches!(c, '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{9fff}' | '\u{ac00}'..='\u{d7af}')
}

/// Whether `c` in the text matches `k` of a pattern under re.I, as
/// Python's sre: an uncased `k` only itself; otherwise any character
/// whose simple lowercase is `k`'s, or one re counts as the same letter.
fn same_letter(k: char, c: char) -> bool {
    if k == c {
        return true;
    }
    if !within(sre_case::CASED, k) {
        return false;
    }
    let lower = tolower(c);
    let lo = tolower(k);
    lower == lo
        || sre_case::EXTRA
            .binary_search_by_key(&lo, |&(from, _)| from)
            .is_ok_and(|i| sre_case::EXTRA[i].1.contains(&lower))
}

fn tolower(c: char) -> char {
    sre_case::LOWER
        .binary_search_by_key(&c, |&(from, _)| from)
        .map_or(c, |i| sre_case::LOWER[i].1)
}

fn within(ranges: &[(char, char)], c: char) -> bool {
    let i = ranges.partition_point(|&(_, last)| last < c);
    ranges.get(i).is_some_and(|&(first, _)| first <= c)
}

#[cfg(test)]
mod tests {
    use super::{Replacements, sre_case, upper, within};
    use serde_json::{Value, json};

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
        let text = r.apply(&format!("mail my email at zip {long}"));
        assert_eq!(r.kept(&text), ["94105", "sam@example.com"]);
        assert!(r.kept("nothing").is_empty());
    }

    fn fixture() -> Value {
        serde_json::from_str(include_str!("../tests/fixtures/replacement-parity.json")).unwrap()
    }

    /// tests/fixtures/replacement_parity.py: what Python's
    /// `prompts.replaced` gives.
    #[test]
    fn replacements_match_python() {
        let fixture = fixture();
        let mut wrong = Vec::new();
        for case in fixture["cases"].as_array().unwrap() {
            let entries: Vec<Value> = case["table"]
                .as_array()
                .unwrap()
                .iter()
                .map(|e| json!({"say":e[0],"write":e[1]}))
                .collect();
            let r = Replacements::parse(Some(&Value::Array(entries))).unwrap();
            let text = case["text"].as_str().unwrap();
            let got = r.apply(text);
            if got != case["out"].as_str().unwrap() {
                wrong.push(format!(
                    "{:?} {text:?}: {got:?}, Python {:?}",
                    case["table"], case["out"]
                ));
            }
        }
        assert!(
            wrong.is_empty(),
            "{} differ:\n{}",
            wrong.len(),
            wrong[..wrong.len().min(20)].join("\n")
        );
    }

    /// The capital at a capitalised place: Python's `str.upper` of every
    /// lowercase character that has one.
    #[test]
    fn capitals_match_python() {
        let fixture = fixture();
        let capitals = fixture["upper"].as_object().unwrap();
        let mut wrong = Vec::new();
        for cp in 0..=char::MAX as u32 {
            let Some(c) = char::from_u32(cp) else {
                continue;
            };
            if !within(sre_case::LOWERCASE, c) {
                continue;
            }
            let ours: String = upper(c).collect();
            let python = capitals
                .get(&c.to_string())
                .and_then(Value::as_str)
                .map_or(c.to_string(), str::to_owned);
            if ours != python {
                wrong.push(format!("{c:?}: {ours:?}, Python {python:?}"));
            }
        }
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }
}
