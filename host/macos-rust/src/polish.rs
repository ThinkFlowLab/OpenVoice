// Clean-up (polish) as the Python host does it (host/sessions/prompts):
// the gate that decides whether the model is needed, the request, and the
// guard that decides whether its edit may replace the transcript. Checked
// against the Python functions themselves (tests/fixtures/polish-parity.json).
use crate::dictionary::Dictionary;
use std::collections::HashMap;

/// Python's `cleanup.txt`, the clean-up model's policy.
const POLICY: &str = include_str!("../../sessions/prompts/cleanup.txt");

// Python's `\w` (str.isalnum or "_"), close enough for dictation.
fn word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

// re.I compares characters case-insensitively; patterns here are lowercase.
fn lower(c: char) -> char {
    c.to_lowercase().next().unwrap_or(c)
}

fn han(c: char) -> bool {
    ('\u{4e00}'..='\u{9fff}').contains(&c)
}

/// Whether `phrase` (lowercase ASCII) occurs in `text` with a word
/// boundary on both sides: Python's `\bphrase\b` with re.I.
fn has_word(text: &[char], phrase: &str) -> bool {
    let p: Vec<char> = phrase.chars().collect();
    (0..text.len()).any(|i| at_word(text, i, &p))
}

fn at_word(text: &[char], i: usize, p: &[char]) -> bool {
    i + p.len() <= text.len()
        && (i == 0 || !word_char(text[i - 1]))
        && text[i..i + p.len()]
            .iter()
            .zip(p)
            .all(|(&c, &q)| lower(c) == q)
        && text.get(i + p.len()).is_none_or(|&c| !word_char(c))
}

fn contains_any(text: &str, needles: &[&str]) -> bool {
    needles.iter().any(|n| text.contains(n))
}

/// A run of `first` then one or more `rest` at `i`, ending at a word
/// boundary: `\bum+\b` is `run(t, i, "u", 'm')`.
fn run(text: &[char], i: usize, first: &str, rest: char) -> bool {
    if i > 0 && word_char(text[i - 1]) {
        return false;
    }
    let mut j = i;
    for f in first.chars() {
        if text.get(j).map(|&c| lower(c)) != Some(f) {
            return false;
        }
        j += 1;
    }
    let start = j;
    while text.get(j).is_some_and(|&c| lower(c) == rest) {
        j += 1;
    }
    j > start && text.get(j).is_none_or(|&c| !word_char(c))
}

/// Python's DISFLUENCY: fillers, stutters and repeats the model removes.
fn disfluent(raw: &str) -> bool {
    let t: Vec<char> = raw.chars().collect();
    // \b(?:um+|uh+|ah+|erm+|hmm+|you know|i mean)\b
    if (0..t.len()).any(|i| {
        run(&t, i, "u", 'm')
            || run(&t, i, "u", 'h')
            || run(&t, i, "a", 'h')
            || run(&t, i, "er", 'm')
            || run(&t, i, "hm", 'm')
    }) || has_word(&t, "you know")
        || has_word(&t, "i mean")
    {
        return true;
    }
    // [呃嗯额唉诶欸]|那个|就是说|(?:^|[，,。])\s*就是
    if t.iter().any(|c| "呃嗯额唉诶欸".contains(*c)) || contains_any(raw, &["那个", "就是说"])
    {
        return true;
    }
    for (i, _) in raw.match_indices("就是") {
        let before = raw[..i].trim_end_matches(char::is_whitespace);
        if before.is_empty() || before.ends_with(['，', ',', '。']) {
            return true;
        }
    }
    repeated_words(&t) || repeated_han(&t)
}

// \b(\w+(?:\W+\w+){0,2})\W+\1\b: one to three words said again, with the
// same separators, case ignored.
fn repeated_words(t: &[char]) -> bool {
    let mut runs = Vec::new();
    let mut i = 0;
    while i < t.len() {
        if word_char(t[i]) {
            let start = i;
            while i < t.len() && word_char(t[i]) {
                i += 1;
            }
            runs.push((start, i));
        } else {
            i += 1;
        }
    }
    let same = |a: (usize, usize), b: (usize, usize)| {
        a.1 - a.0 == b.1 - b.0
            && t[a.0..a.1]
                .iter()
                .zip(&t[b.0..b.1])
                .all(|(&x, &y)| lower(x) == lower(y))
    };
    (0..runs.len()).any(|i| {
        (1..=3).any(|k| {
            i + 2 * k <= runs.len()
                && same(
                    (runs[i].0, runs[i + k - 1].1),
                    (runs[i + k].0, runs[i + 2 * k - 1].1),
                )
        })
    })
}

// ([\u4e00-\u9fff]{1,3})\2 and ([\u4e00-\u9fff]{2,4})[，,]\s*\3
fn repeated_han(t: &[char]) -> bool {
    let all_han = |s: &[char]| s.iter().all(|&c| han(c));
    (0..t.len()).any(|i| {
        (1..=3).any(|n| {
            i + 2 * n <= t.len() && all_han(&t[i..i + n]) && t[i..i + n] == t[i + n..i + 2 * n]
        }) || (2..=4).any(|n| {
            if i + n >= t.len() || !all_han(&t[i..i + n]) || !matches!(t[i + n], '，' | ',') {
                return false;
            }
            let mut j = i + n + 1;
            while j < t.len() && t[j].is_whitespace() {
                j += 1;
            }
            j + n <= t.len() && t[i..i + n] == t[j..j + n]
        })
    })
}

const CUES: &[&str] = &[
    "no",
    "nope",
    "not",
    "sorry",
    "actually",
    "wait",
    "i mean",
    "rather",
    "make it",
    "make that",
    "scratch that",
    "change that",
    "instead",
];

/// Python's `corrected`: a spoken self-correction may be in the transcript.
pub fn corrected(raw: &str) -> bool {
    let t: Vec<char> = raw.chars().collect();
    CUES.iter().any(|cue| has_word(&t, cue))
        || contains_any(
            raw,
            &[
                "不对",
                "不是",
                "哦不",
                "噢不",
                "啊不",
                "说错",
                "我是说",
                "我的意思是",
                "改成",
                "应该是",
                "更正",
            ],
        )
        || raw
            .match_indices('不')
            .any(|(i, _)| raw[i + '不'.len_utf8()..].starts_with(['，', ',', '、', ' ']))
}

/// Python's `needs_polish` for a request with the default style and no
/// instructions or stutter (which this host does not accept): false when
/// the model would only copy the transcript.
pub fn needs_polish(raw: &str, dictionary: &Dictionary) -> bool {
    dictionary.alias_in(raw) || disfluent(raw) || corrected(raw)
}

/// Python's `chinese`: at least as many Han characters as Latin words.
pub fn chinese(s: &str) -> bool {
    let han_count = s.chars().filter(|&c| han(c)).count();
    let latin = s
        .split(|c: char| !c.is_ascii_alphabetic())
        .filter(|w| !w.is_empty())
        .count();
    han_count > 0 && han_count >= latin
}

/// The clean-up request's messages, as Python's `messages`: the policy and
/// the transcript's language, then the settings and transcript as JSON.
/// `settings`: the request's style, dictionary and context as Python dumps
/// them (`listen::Options::settings`).
pub fn messages(raw: &str, settings: &str) -> serde_json::Value {
    let lang = if chinese(raw) {
        "Chinese (keep English words as they are; still remove 呃, 嗯 and filler 那个)"
    } else {
        "English"
    };
    let mut envelope = String::from("{\"settings\": ");
    envelope.push_str(settings);
    envelope.push_str(", \"transcript\": ");
    py_string(&mut envelope, raw);
    envelope.push('}');
    serde_json::json!([
        {"role": "system", "content": format!("{POLICY}\n\nThis transcript is in {lang}. Return it in {lang}.")},
        {"role": "user", "content": envelope},
    ])
}

/// A string as Python's `json.dumps(..., ensure_ascii=False)` writes it.
pub fn py_string(out: &mut String, s: &str) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
}

// Python's NFKC + casefold, for the forms dictation produces: full-width
// ASCII and the ideographic space become ASCII; ß folds to "ss".
fn normalize(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        let c = match c as u32 {
            0xff01..=0xff5e => char::from_u32(c as u32 - 0xfee0).unwrap_or(c),
            0x3000 => ' ',
            _ => c,
        };
        if c == 'ß' {
            out.push_str("ss");
        } else {
            out.extend(c.to_lowercase());
        }
    }
    out.replace('’', "'")
}

/// Python's `words`: `[a-z0-9]+(?:'[a-z0-9]+)*|[^\W_]` on the normalized text.
pub fn words(s: &str) -> Vec<String> {
    let t: Vec<char> = normalize(s).chars().collect();
    let ascii = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit();
    scan(&t, ascii, |c| word_char(c) && c != '_')
}

/// Python's `tokens`: `\d+|[a-z]+(?:'[a-z]+)*|[^\W\d_]`, with "p.m." as "pm"
/// and "a.m." as "am".
fn tokens(s: &str) -> Vec<String> {
    let text = normalize(s).replace("p.m.", "pm").replace("a.m.", "am");
    let t: Vec<char> = text.chars().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < t.len() {
        if t[i].is_ascii_digit() {
            let start = i;
            while i < t.len() && t[i].is_ascii_digit() {
                i += 1;
            }
            out.push(t[start..i].iter().collect());
        } else if t[i].is_ascii_lowercase() {
            let end = apostrophe_run(&t, i, |c| c.is_ascii_lowercase());
            out.push(t[i..end].iter().collect());
            i = end;
        } else {
            if word_char(t[i]) && t[i] != '_' && !t[i].is_numeric() {
                out.push(t[i].to_string());
            }
            i += 1;
        }
    }
    out
}

// The end of `x+(?:'x+)*` starting at `i`.
fn apostrophe_run(t: &[char], mut i: usize, x: impl Fn(char) -> bool) -> usize {
    while i < t.len() && x(t[i]) {
        i += 1;
    }
    while i + 1 < t.len() && t[i] == '\'' && x(t[i + 1]) {
        i += 1;
        while i < t.len() && x(t[i]) {
            i += 1;
        }
    }
    i
}

fn scan(
    t: &[char],
    run: impl Fn(char) -> bool + Copy,
    single: impl Fn(char) -> bool,
) -> Vec<String> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < t.len() {
        if run(t[i]) {
            let end = apostrophe_run(t, i, run);
            out.push(t[i..end].iter().collect());
            i = end;
        } else {
            if single(t[i]) {
                out.push(t[i].to_string());
            }
            i += 1;
        }
    }
    out
}

const CUE_WORDS: &[&str] = &[
    "no", "nope", "not", "sorry", "actually", "wait", "i", "mean", "rather", "make", "it", "that",
    "scratch", "change", "instead", "oh", "um", "uh", "ah", "hmm", "er", "erm",
];

// Python's MEANING_NEGATION.
fn negation(s: &str) -> bool {
    let t: Vec<char> = s.chars().collect();
    ["not", "never", "nothing"].iter().any(|w| has_word(&t, w))
        || (0..t.len()).any(|i| {
            i + 3 <= t.len()
                && lower(t[i]) == 'n'
                && t[i + 1] == '\''
                && lower(t[i + 2]) == 't'
                && t.get(i + 3).is_none_or(|&c| !word_char(c))
        })
        || contains_any(s, &["不要", "不想", "不能", "不会", "不用", "没", "别"])
}

fn counts(ws: &[String]) -> HashMap<&str, usize> {
    let mut map = HashMap::new();
    for w in ws {
        *map.entry(w.as_str()).or_default() += 1;
    }
    map
}

// Counter(a) - Counter(b): what `a` has more of.
fn lost<'a>(a: &'a [String], b: &[String]) -> Vec<(&'a str, usize)> {
    let have = counts(b);
    counts(a)
        .into_iter()
        .filter_map(|(w, n)| {
            let m = have.get(w).copied().unwrap_or(0);
            (n > m).then(|| (w, n - m))
        })
        .collect()
}

fn bad_correction(raw: &str, candidate: &str) -> bool {
    if negation(raw) && !negation(candidate) {
        return true;
    }
    let raw_tokens = tokens(raw);
    let gone = lost(&raw_tokens, &tokens(candidate));
    !gone.is_empty()
        && gone.iter().all(|(w, _)| CUE_WORDS.contains(w))
        && gone.iter().any(|(w, _)| {
            matches!(
                *w,
                "sorry" | "actually" | "no" | "nope" | "wait" | "instead" | "rather"
            )
        })
}

fn only_deleted(raw: &str, candidate: &str) -> bool {
    let (before, after) = (tokens(raw), tokens(candidate));
    let added: usize = lost(&after, &before).iter().map(|(_, n)| n).sum();
    !after.is_empty()
        && added <= after.len() / 10
        && 0.3 * before.len() as f64 <= after.len() as f64
        && after.len() <= before.len()
}

/// Python's `without_repeats`: each run of 1–3 words said twice or more in
/// a row kept once (`Some(true)`) or, said three times or more, left out
/// (`Some(false)`); `None` leaves the words as they are.
fn without_repeats(ws: &[String], keep: Option<bool>) -> Vec<String> {
    let Some(keep) = keep else {
        return ws.to_vec();
    };
    let mut out = Vec::new();
    let mut i = 0;
    'outer: while i < ws.len() {
        for n in [3, 2, 1] {
            if i + 2 * n <= ws.len() && ws[i..i + n] == ws[i + n..i + 2 * n] {
                let start = i;
                i += n;
                while i + n <= ws.len() && ws[i..i + n] == ws[start..start + n] {
                    i += n;
                }
                if keep || (i - start) / n < 3 {
                    out.extend_from_slice(&ws[start..start + n]);
                }
                continue 'outer;
            }
        }
        out.push(ws[i].clone());
        i += 1;
    }
    out
}

// Python's QUESTION, on the transcript without leading hesitation.
fn question(raw: &str) -> bool {
    let mut rest = raw;
    // ^(?:(?:um|uh|erm|so|well)\b[\s,.]*)+
    'strip: loop {
        for lead in ["um", "uh", "erm", "so", "well"] {
            let t: Vec<char> = rest.chars().collect();
            let p: Vec<char> = lead.chars().collect();
            if at_word(&t, 0, &p) {
                rest = rest[lead.len()..]
                    .trim_start_matches(|c: char| c.is_whitespace() || c == ',' || c == '.');
                continue 'strip;
            }
        }
        break;
    }
    let t: Vec<char> = rest.chars().collect();
    ["who", "what", "where", "when", "why", "how", "which"]
        .iter()
        .any(|w| has_word(&t, w))
        || [
            "do", "does", "did", "can", "could", "should", "would", "will", "is", "are", "was",
            "were", "have", "has",
        ]
        .iter()
        .any(|w| at_word(&t, 0, &w.chars().collect::<Vec<_>>()))
        || rest.contains(['?', '？', '吗', '嗎', '么', '麼', '呢'])
        || contains_any(
            rest,
            &[
                "什么",
                "為什麼",
                "怎么",
                "怎樣",
                "如何",
                "是不是",
                "会不会",
                "會不會",
            ],
        )
}

/// Whether the clean-up model's edit may replace the transcript: Python's
/// guard, then two checks Python lacks (#318), which refuse edits that
/// change meaning while keeping the words: a symbol lost, changed or moved
/// ("$50" -> "50", "x > y" -> "x < y"), or "not not" collapsed.
pub fn accepted(raw: &str, candidate: &str, dictionary: &Dictionary) -> bool {
    python_accepted(raw, candidate, dictionary)
        && symbols_kept(raw, candidate)
        && double_negation_kept(raw, candidate)
}

/// Python's `accepted`. A self-correction may delete words but not add any
/// or flip the meaning; a question must stay the same question; any other
/// edit must stay close to what was said.
fn python_accepted(raw: &str, candidate: &str, dictionary: &Dictionary) -> bool {
    if candidate.trim().is_empty() {
        return false;
    }
    let comparable = dictionary.as_terms_in(raw, candidate);
    let (before, after) = (words(&comparable), words(candidate));
    if corrected(raw) {
        if bad_correction(&comparable, candidate) {
            return false;
        }
        if only_deleted(&comparable, candidate) {
            return true;
        }
    }
    if question(raw) {
        let fillers = ["um", "uh", "erm", "hmm", "ah", "呃", "嗯"];
        let kept = |ws: &[String], keep| {
            let plain: Vec<String> = ws
                .iter()
                .filter(|w| !fillers.contains(&w.as_str()))
                .cloned()
                .collect();
            without_repeats(&plain, Some(keep))
        };
        let asked = raw.trim_end().ends_with(['?', '？']);
        return [true, false]
            .iter()
            .any(|&keep| kept(&before, keep) == kept(&after, keep))
            && (!asked || candidate.trim_end().ends_with(['?', '？']));
    }
    !after.is_empty()
        && [None, Some(true), Some(false)].iter().any(|&keep| {
            ratio(
                &without_repeats(&before, keep),
                &without_repeats(&after, keep),
            ) >= 0.70
        })
}

// A symbol that carries meaning, with the letters and digits it touches:
// "$50", "x>y", ">", "-5" (a minus sign: before a digit, after no word).
// (unit, what it touches)
fn symbol_units(s: &str) -> Vec<(String, Vec<String>)> {
    let t: Vec<char> = normalize(s).chars().collect();
    let alnum = |c: &char| c.is_alphanumeric();
    let mut out = Vec::new();
    for i in 0..t.len() {
        let c = t[i];
        let minus = c == '-'
            && t.get(i + 1).is_some_and(char::is_ascii_digit)
            && (i == 0 || !word_char(t[i - 1]));
        if !minus && !"$€£¥₹%‰<>=+#@&*/\\^~|".contains(c) {
            continue;
        }
        let mut start = i;
        while start > 0 && alnum(&t[start - 1]) {
            start -= 1;
        }
        let mut end = i + 1;
        while end < t.len()
            && (alnum(&t[end])
                || (t[end] == '.'
                    && t.get(end + 1).is_some_and(char::is_ascii_digit)
                    && end > i + 1))
        {
            end += 1;
        }
        let touched = [&t[start..i], &t[i + 1..end]]
            .iter()
            .filter(|side| !side.is_empty())
            .map(|side| side.iter().collect())
            .collect();
        out.push((t[start..end].iter().collect(), touched));
    }
    out
}

/// The symbols as said, in order. After a self-correction ("$5. No, $10")
/// some may go, but not a symbol whose number stays ("$50" -> "50").
fn symbols_kept(raw: &str, candidate: &str) -> bool {
    let (before, after) = (symbol_units(raw), symbol_units(candidate));
    let units = |u: &[(String, Vec<String>)]| u.iter().map(|(s, _)| s.clone()).collect::<Vec<_>>();
    if units(&before) == units(&after) {
        return true;
    }
    if !corrected(raw) {
        return false;
    }
    let written = words(candidate).join(" ");
    let mut next = after.iter().peekable();
    for (unit, touched) in &before {
        if next.peek().is_some_and(|(u, _)| u == unit) {
            next.next();
        } else if touched.iter().any(|w| {
            words(w)
                .iter()
                .all(|part| written.split(' ').any(|x| x == part))
        }) {
            return false;
        }
    }
    next.peek().is_none()
}

/// Each "not not" said is still there: dropping one flips the meaning.
fn double_negation_kept(raw: &str, candidate: &str) -> bool {
    let pairs = |s: &str| {
        words(s)
            .windows(2)
            .filter(|w| w[0] == "not" && w[1] == "not")
            .count()
    };
    pairs(candidate) >= pairs(raw)
}

/// difflib's `SequenceMatcher(None, a, b).ratio()`, autojunk included.
fn ratio(a: &[String], b: &[String]) -> f64 {
    let total = a.len() + b.len();
    if total == 0 {
        return 1.0;
    }
    let mut b2j: HashMap<&str, Vec<usize>> = HashMap::new();
    for (j, w) in b.iter().enumerate() {
        b2j.entry(w).or_default().push(j);
    }
    if b.len() >= 200 {
        let popular = b.len() / 100 + 1;
        b2j.retain(|_, js| js.len() <= popular);
    }
    let longest = |alo: usize, ahi: usize, blo: usize, bhi: usize| {
        let (mut besti, mut bestj, mut best) = (alo, blo, 0);
        let mut j2len: HashMap<usize, usize> = HashMap::new();
        for (i, word) in a.iter().enumerate().take(ahi).skip(alo) {
            let mut next = HashMap::new();
            for &j in b2j.get(word.as_str()).map_or(&[][..], Vec::as_slice) {
                if j < blo {
                    continue;
                }
                if j >= bhi {
                    break;
                }
                let k = j
                    .checked_sub(1)
                    .and_then(|p| j2len.get(&p))
                    .copied()
                    .unwrap_or(0)
                    + 1;
                next.insert(j, k);
                if k > best {
                    (besti, bestj, best) = (i + 1 - k, j + 1 - k, k);
                }
            }
            j2len = next;
        }
        // No junk, so popular elements extend a match like any other.
        while besti > alo && bestj > blo && a[besti - 1] == b[bestj - 1] {
            (besti, bestj, best) = (besti - 1, bestj - 1, best + 1);
        }
        while besti + best < ahi && bestj + best < bhi && a[besti + best] == b[bestj + best] {
            best += 1;
        }
        (besti, bestj, best)
    };
    let mut matched = 0;
    let mut queue = vec![(0, a.len(), 0, b.len())];
    while let Some((alo, ahi, blo, bhi)) = queue.pop() {
        let (i, j, k) = longest(alo, ahi, blo, bhi);
        if k > 0 {
            matched += k;
            if alo < i && blo < j {
                queue.push((alo, i, blo, j));
            }
            if i + k < ahi && j + k < bhi {
                queue.push((i + k, ahi, j + k, bhi));
            }
        }
    }
    2.0 * matched as f64 / total as f64
}

/// Python's `prompts.literal`, for terminals, code and search fields: the
/// transcript without fillers, aliases as their terms, no trailing full
/// stop, and no capital the recognizer added to an ordinary first word
/// ("Git status." -> "git status"; README, I, iOS and GB10 stay).
pub fn literal(raw: &str, dictionary: &Dictionary) -> String {
    let mut t = dictionary.apply_aliases(&crate::summary::unfill(raw));
    if (t.ends_with('.') && !t.ends_with("..")) || t.ends_with('。') {
        t.pop();
    }
    // `[A-Za-z]+(?=\W|$)` at the start: a run of ASCII letters followed by
    // the end or a character that is not a letter, digit or underscore.
    let run = t.bytes().take_while(u8::is_ascii_alphabetic).count();
    let next = t[run..].chars().next();
    let word = &t[..run];
    if run >= 2
        && !next.is_some_and(word_char)
        && word.as_bytes()[0].is_ascii_uppercase()
        && word[1..].bytes().all(|b| b.is_ascii_lowercase())
    {
        t[..1].make_ascii_lowercase();
    }
    t
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn fixture() -> Value {
        serde_json::from_str(include_str!("../tests/fixtures/polish-parity.json")).unwrap()
    }

    fn strings(v: &Value) -> Vec<String> {
        v.as_array()
            .unwrap()
            .iter()
            .map(|s| s.as_str().unwrap().to_owned())
            .collect()
    }

    #[test]
    fn the_gate_matches_python() {
        let f = fixture();
        let none = Dictionary::default();
        let mut wrong = Vec::new();
        for case in f["gate"].as_array().unwrap() {
            let raw = case["raw"].as_str().unwrap();
            for (name, ours, theirs) in [
                (
                    "needs_polish",
                    needs_polish(raw, &none),
                    &case["needs_polish"],
                ),
                ("corrected", corrected(raw), &case["corrected"]),
                ("chinese", chinese(raw), &case["chinese"]),
            ] {
                if theirs != ours {
                    wrong.push(format!("{name}({raw:?}) = {ours}"));
                }
            }
            if words(raw) != strings(&case["words"]) {
                wrong.push(format!("words({raw:?}) = {:?}", words(raw)));
            }
            if tokens(raw) != strings(&case["tokens"]) {
                wrong.push(format!("tokens({raw:?}) = {:?}", tokens(raw)));
            }
        }
        let terms = Dictionary::parse(Some(&f["dictionary"])).unwrap();
        for case in f["gate_dictionary"].as_array().unwrap() {
            let raw = case["raw"].as_str().unwrap();
            if case["needs_polish"] != needs_polish(raw, &terms) {
                wrong.push(format!("needs_polish({raw:?}, terms)"));
            }
        }
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    #[test]
    fn the_guard_matches_python() {
        let f = fixture();
        let none = Dictionary::default();
        let terms = Dictionary::parse(Some(&f["dictionary"])).unwrap();
        let mut wrong = Vec::new();
        for (key, dictionary) in [("accept", &none), ("accept_dictionary", &terms)] {
            for case in f[key].as_array().unwrap() {
                let (raw, candidate) = (
                    case["raw"].as_str().unwrap(),
                    case["candidate"].as_str().unwrap(),
                );
                if case["ok"] != python_accepted(raw, candidate, dictionary) {
                    wrong.push(format!(
                        "{key}({raw:?}, {candidate:?}) should be {}",
                        case["ok"]
                    ));
                }
            }
        }
        assert!(
            wrong.is_empty(),
            "{} wrong:\n{}",
            wrong.len(),
            wrong.join("\n")
        );
    }

    #[test]
    fn the_request_matches_python() {
        for case in fixture()["messages"].as_array().unwrap() {
            let raw = case["raw"].as_str().unwrap();
            let given = &case["options"];
            // As a polish request: the context picks the style.
            let style = crate::context::Context::parse(given.get("context"))
                .unwrap()
                .style();
            let settings =
                crate::listen::settings(style, given.get("dictionary"), given.get("context"));
            assert_eq!(
                messages(raw, &settings),
                case["messages"],
                "{raw:?} {given}"
            );
        }
    }

    #[test]
    fn meaning_checks_refuse_what_python_lets_through() {
        let none = Dictionary::default();
        for (raw, edit) in [
            ("Um, price is $50.", "Price is 50."),
            ("Um, x > y.", "x < y."),
            ("Um, pay $5 or 10.", "Pay 5 or $10."),
            ("um pay $5 or 10.", "Pay 5 or $10."),
            ("Um, compare -5 and 10.", "Compare 5 and -10."),
            ("Um, it's 50% done.", "It's 50 done."),
            ("I am not not going", "I am not going"),
            ("um I am not not going", "I am not going."),
            ("um so the price is not $50", "So the price is not 50"),
        ] {
            assert!(python_accepted(raw, edit, &none), "{raw}");
            assert!(!accepted(raw, edit, &none), "{raw} -> {edit}");
        }
        for (raw, edit) in [
            ("Um, price is $50.", "Price is $50."),
            ("Pay $5. No, $10.", "Pay $10."),
            ("Um, x > y.", "x > y."),
            ("um I am not not going", "I am not not going."),
            ("um the e-mail is ready", "The e-mail is ready."),
            (
                "I mean, we should, you know, ship it on Friday.",
                "We should ship it on Friday.",
            ),
            ("I I think so.", "I think so."),
        ] {
            assert!(accepted(raw, edit, &none), "{raw} -> {edit}");
        }
    }

    /// The two checks refuse few of the edits Python accepts in the fixture.
    #[test]
    fn meaning_checks_are_rare_on_the_fixture() {
        let f = fixture();
        let none = Dictionary::default();
        let refused: Vec<String> = f["accept"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|c| c["ok"] == true)
            .filter_map(|c| {
                let (raw, edit) = (c["raw"].as_str().unwrap(), c["candidate"].as_str().unwrap());
                (!accepted(raw, edit, &none)).then(|| format!("{raw:?} -> {edit:?}"))
            })
            .collect();
        println!("{}", refused.join("\n"));
        assert!(refused.len() <= 5, "{}", refused.join("\n"));
    }

    #[test]
    fn ratio_matches_difflib() {
        for case in fixture()["ratio"].as_array().unwrap() {
            let (a, b) = (strings(&case[0]), strings(&case[1]));
            // serde_json may read the last digit of a float one ulp off.
            let expected = case[2].as_f64().unwrap();
            assert!((ratio(&a, &b) - expected).abs() < 1e-12, "{a:?} {b:?}");
        }
    }

    #[test]
    fn literal_matches_python() {
        let none = Dictionary::default();
        assert_eq!(literal("Git status.", &none), "git status");
        assert_eq!(literal("Um, git status.", &none), "git status");
        assert_eq!(literal("README first.", &none), "README first");
        assert_eq!(literal("I think so.", &none), "I think so");
        assert_eq!(literal("iOS build...", &none), "iOS build...");
        assert_eq!(literal("Hello123 now.", &none), "Hello123 now");
        assert_eq!(literal("Héllo there", &none), "Héllo there");
        assert_eq!(literal("Ls -la", &none), "ls -la");
        assert_eq!(literal("列出文件。", &none), "列出文件");
        let aliases = serde_json::json!([{"term":"kubectl","aliases":["cube control"]}]);
        let aliases = Dictionary::parse(Some(&aliases)).unwrap();
        assert_eq!(
            literal("Run cube control get pods.", &aliases),
            "run kubectl get pods"
        );
    }
}
