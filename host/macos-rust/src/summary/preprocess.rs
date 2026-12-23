// Python's `prompts.unfill`, which summarize and translate apply first:
// the transcript without um, uh, ah, er, hmm, 呃 and 嗯. Checked against the
// Python function (tests/fixtures/summary-parity.json).
use super::numbers::word_char;
use crate::noise::space;
use regex::Regex;
use std::sync::LazyLock;

// Python's `\b(?:u+h+m*|u+m+|a+h+|e+r+m*|h+m+|m{2,})\b` with re.I: a whole
// word, so the letters are its whole run of word characters.
static HESITATION: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"^(?:u+h+m*|u+m+|a+h+|e+r+m*|h+m+|m{2,})$").unwrap());
static MARK_DOT: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"([.!?。！？])(?: +\.|[\s\x1c-\x1f]*。)").unwrap());
static BLANKS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[ \t]{2,}").unwrap());
static BEFORE_MARK: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[\s\x1c-\x1f]+([,.!?，。！？])").unwrap());
static LEADING: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[\s\x1c-\x1f,，、.。]+").unwrap());

fn comma(c: char) -> bool {
    ",，、".contains(c)
}

/// Python's FILLER core at `q`: a hesitation word or a run of 呃 and 嗯.
fn core(c: &[char], q: usize) -> Option<usize> {
    let first = *c.get(q)?;
    if word_char(first) && (q == 0 || !word_char(c[q - 1])) {
        let mut end = q;
        while end < c.len() && word_char(c[end]) {
            end += 1;
        }
        let word: String = c[q..end].iter().collect();
        if word.is_ascii() && HESITATION.is_match(&word.to_ascii_lowercase()) {
            return Some(end);
        }
    }
    if first == '呃' || first == '嗯' {
        let mut end = q;
        while end < c.len() && (c[end] == '呃' || c[end] == '嗯') {
            end += 1;
        }
        return Some(end);
    }
    None
}

/// Python's FILLER at `p`: `(?:[,，、]\s*)?` core `(?:\s*[,，、])?`.
fn filler(c: &[char], p: usize) -> Option<usize> {
    let end = if comma(c[p]) {
        let mut q = p + 1;
        while q < c.len() && space(c[q]) {
            q += 1;
        }
        core(c, q)?
    } else {
        core(c, p)?
    };
    let mut after = end;
    while after < c.len() && space(c[after]) {
        after += 1;
    }
    Some(if after < c.len() && comma(c[after]) {
        after + 1
    } else {
        end
    })
}

pub(crate) fn unfill(text: &str) -> String {
    let c: Vec<char> = text.chars().collect();
    let mut kept = String::with_capacity(text.len());
    let mut p = 0;
    while p < c.len() {
        match filler(&c, p) {
            Some(end) => p = end,
            None => {
                kept.push(c[p]);
                p += 1;
            }
        }
    }
    // "again. Hmm. Can" left "again. . Can".
    let t = MARK_DOT.replace_all(&kept, "$1");
    let t = BLANKS.replace_all(&t, " ");
    let t = BEFORE_MARK.replace_all(&t, "$1");
    let t = LEADING.replace(&t, "");
    let t = t.trim_end_matches(|c| " ,，、".contains(c));
    if t.is_empty() {
        text.to_owned()
    } else {
        t.to_owned()
    }
}

/// The text to summarize: as Python, hesitations go first in English and
/// Chinese only ("er" is a German word).
pub fn prepare(raw: &str, language: &str) -> String {
    if language == "en" || language == "zh" {
        unfill(raw)
    } else {
        raw.to_owned()
    }
}
