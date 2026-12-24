// The user's dictionary (`DictateOptions.dictionary`): terms the recognizer
// should spell as written, each with up to 10 aliases, as Python's `Term`.
use serde_json::Value;

/// At most 500 entries; a term and each alias at most 100 characters.
#[derive(Default)]
pub struct Dictionary(Vec<Entry>);

struct Entry {
    term: String,
    aliases: Vec<String>,
}

impl Dictionary {
    /// `None` for anything Python's strict model refuses: a non-list, too
    /// many entries, an unknown key, a missing term, or a non-string.
    pub fn parse(given: Option<&Value>) -> Option<Self> {
        let Some(given) = given else {
            return Some(Self::default());
        };
        let entries = given.as_array().filter(|a| a.len() <= 500)?;
        let text = |v: &Value| {
            v.as_str()
                .filter(|s| s.chars().count() <= 100)
                .map(str::to_owned)
        };
        let mut out = Vec::with_capacity(entries.len());
        for entry in entries {
            let fields = entry.as_object()?;
            if fields.keys().any(|k| k != "term" && k != "aliases") {
                return None;
            }
            let aliases = match fields.get("aliases") {
                None => Vec::new(),
                Some(list) => list
                    .as_array()
                    .filter(|a| a.len() <= 10)?
                    .iter()
                    .map(text)
                    .collect::<Option<_>>()?,
            };
            out.push(Entry {
                term: text(fields.get("term")?)?,
                aliases,
            });
        }
        Some(Self(out))
    }

    /// The recognizer's `prompt`: every term, comma-separated, as Python
    /// sends it. `None` for an empty dictionary.
    pub fn prompt(&self) -> Option<String> {
        self.prompt_with(&[])
    }

    /// Python's recognizer prompt in a listen session: the user's own
    /// terms, then the session's terms from their notes that are not
    /// among them (case-folded).
    pub fn prompt_with(&self, session: &[String]) -> Option<String> {
        let own: Vec<&str> = self.0.iter().map(|e| e.term.as_str()).collect();
        let mine: std::collections::HashSet<String> =
            own.iter().map(|t| crate::noise::casefold(t)).collect();
        let words: Vec<&str> = own
            .iter()
            .copied()
            .chain(
                session
                    .iter()
                    .map(String::as_str)
                    .filter(|t| !mine.contains(&crate::noise::casefold(t))),
            )
            .collect();
        (!words.is_empty()).then(|| words.join(", "))
    }

    /// The terms as Python's `{item.term for item in opts.dictionary}`.
    pub fn all_terms(&self) -> Vec<String> {
        self.0.iter().map(|e| e.term.clone()).collect()
    }

    /// The non-empty terms, for the translation and summary prompts.
    pub fn terms(&self) -> impl Iterator<Item = &str> {
        self.0
            .iter()
            .map(|e| e.term.as_str())
            .filter(|t| !t.is_empty())
    }

    /// Whether any alias occurs in `text`, case ignored, anywhere (Python's
    /// `needs_polish`): the clean-up model writes it as its term.
    pub fn alias_in(&self, text: &str) -> bool {
        let lowered = text.to_lowercase();
        self.0.iter().any(|e| {
            e.aliases
                .iter()
                .any(|a| !a.is_empty() && lowered.contains(&a.to_lowercase()))
        })
    }

    /// `raw` with the aliases of each term the model wrote in `candidate`
    /// replaced by that term (Python's `accepted`): an alias the model
    /// replaced with its term is not a change.
    pub fn as_terms_in(&self, raw: &str, candidate: &str) -> String {
        let written = candidate.to_lowercase();
        replace_words(
            raw,
            self.0.iter().filter(|entry| {
                !entry.term.is_empty() && written.contains(&entry.term.to_lowercase())
            }),
        )
    }

    /// Each alias written as its term, for Python's `literal()`: whole
    /// words, case ignored.
    pub fn apply_aliases(&self, text: &str) -> String {
        replace_words(text, self.0.iter())
    }
}

/// Every alias of `entries` in `text` written as its term, in one pass
/// over the text: the longest alias at a place wins, the first entry on a
/// tie, and a term written in is never matched again. Python replaces one
/// entry and alias after another, so a term holding another entry's alias
/// is replaced again there: with 500 entries the text could grow without
/// bound (#357).
fn replace_words<'a>(text: &str, entries: impl Iterator<Item = &'a Entry>) -> String {
    let mut aliases: Vec<(Vec<char>, &str)> = entries
        .flat_map(|entry| {
            entry
                .aliases
                .iter()
                .filter(|a| !a.is_empty())
                .map(|alias| (alias.chars().collect(), entry.term.as_str()))
        })
        .collect();
    // Stable: equal lengths keep the dictionary's order.
    aliases.sort_by_key(|(alias, _)| std::cmp::Reverse(alias.len()));
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut out = String::with_capacity(text.len());
    let mut copied = 0;
    let mut i = 0;
    while i < chars.len() {
        let before = i.checked_sub(1).map(|j| chars[j].1);
        let found = boundary(before)
            .then(|| {
                aliases.iter().find(|(alias, _)| {
                    i + alias.len() <= chars.len()
                        && boundary(chars.get(i + alias.len()).map(|c| c.1))
                        && alias
                            .iter()
                            .zip(&chars[i..])
                            .all(|(&p, &(_, c))| same(p, c))
                })
            })
            .flatten();
        match found {
            Some((alias, term)) => {
                out.push_str(&text[copied..chars[i].0]);
                out.push_str(term);
                i += alias.len();
                copied = chars.get(i).map_or(text.len(), |c| c.0);
            }
            None => i += 1,
        }
    }
    out.push_str(&text[copied..]);
    out
}

// Python's `(?<![a-z0-9])alias(?![a-z0-9])` with re.I.
fn boundary(c: Option<char>) -> bool {
    !c.is_some_and(|c| c.is_ascii_alphanumeric())
}

fn same(a: char, b: char) -> bool {
    a == b || a.to_lowercase().eq(b.to_lowercase())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn parse(v: Value) -> Option<Dictionary> {
        Dictionary::parse(Some(&v))
    }

    // As Python's process: the user's own terms first, then the session's
    // from their notes, case-folded against the own ones.
    #[test]
    fn session_terms_follow_the_users_own() {
        let d = parse(json!([{"term":"Qwen3"},{"term":"Straße"}])).unwrap();
        let session = ["qwen3", "STRASSE", "MCP", "Late"].map(String::from);
        assert_eq!(
            d.prompt_with(&session).as_deref(),
            Some("Qwen3, Straße, MCP, Late")
        );
        assert_eq!(d.all_terms(), ["Qwen3", "Straße"]);
        let empty = Dictionary::parse(None).unwrap();
        assert_eq!(
            empty.prompt_with(&session[2..]).as_deref(),
            Some("MCP, Late")
        );
        assert!(empty.prompt_with(&[]).is_none());
    }

    #[test]
    fn parses_as_python_strictly() {
        assert!(Dictionary::parse(None).unwrap().prompt().is_none());
        assert!(parse(json!([])).unwrap().prompt().is_none());
        let d = parse(json!([{"term":"Qwen3","aliases":["qwen 3"]},{"term":"vLLM"}])).unwrap();
        assert_eq!(d.prompt().as_deref(), Some("Qwen3, vLLM"));
        for bad in [
            json!(null),
            json!({}),
            json!([{"aliases":[]}]),
            json!([{"term":1}]),
            json!([{"term":"a","aliases":"b"}]),
            json!([{"term":"a","aliases":[null]}]),
            json!([{"term":"a","extra":1}]),
            json!([{"term":"x".repeat(101)}]),
            json!([{"term":"a","aliases":vec!["b"; 11]}]),
            json!(vec![json!({"term":"a"}); 501]),
        ] {
            assert!(parse(bad.clone()).is_none(), "{bad}");
        }
        assert!(parse(json!([{"term":"界".repeat(100)}])).is_some());
    }

    #[test]
    fn terms_skip_empty_ones_but_the_prompt_keeps_them() {
        let d = parse(json!([{"term":""},{"term":"Hy-MT2"}])).unwrap();
        assert_eq!(d.terms().collect::<Vec<_>>(), ["Hy-MT2"]);
        assert_eq!(d.prompt().as_deref(), Some(", Hy-MT2"));
    }

    #[test]
    fn aliases_become_terms_on_whole_words_only() {
        let d = parse(json!([
            {"term":"openJiuwen","aliases":["open jiuwen"]},
            {"term":"Qwen3","aliases":["qwen 3","",  "Q3"]}
        ]))
        .unwrap();
        assert_eq!(
            d.apply_aliases("Open Jiuwen runs qwen 3, not q3x or xq3."),
            "openJiuwen runs Qwen3, not q3x or xq3."
        );
        assert_eq!(d.apply_aliases("用 qwen 3 吧"), "用 Qwen3 吧");
        assert_eq!(d.apply_aliases("q3 q3"), "Qwen3 Qwen3");
        assert_eq!(d.apply_aliases("nothing here"), "nothing here");
    }

    // One pass (#357): a term written in is not matched again, the longest
    // alias at a place wins, and the first entry on a tie.
    #[test]
    fn aliases_are_replaced_in_one_pass() {
        let d = parse(json!([
            {"term":"b b b","aliases":["a"]},
            {"term":"x","aliases":["b", "a"]},
            {"term":"York","aliases":["york"]},
            {"term":"NYC","aliases":["new york"]}
        ]))
        .unwrap();
        assert_eq!(d.apply_aliases("a and b"), "b b b and x");
        assert_eq!(d.apply_aliases("New York, york"), "NYC, York");
        assert_eq!(d.as_terms_in("a b", "b b b"), "b b b b");
        // Each alias a term of 50 aliases: replaced again, one word would
        // become 50^500. In one pass it is 99 characters.
        let term = vec!["a"; 50].join(" ");
        let chain: Vec<Value> = (0..500)
            .map(|_| json!({"term": term, "aliases": ["a"]}))
            .collect();
        let d = parse(Value::Array(chain)).unwrap();
        assert_eq!(d.apply_aliases("a"), term);
    }
}
