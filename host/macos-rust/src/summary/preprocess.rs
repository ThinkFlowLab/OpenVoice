use super::han;
use crate::translate::filler;

const CLAUSE: &str = ".!?。！？,，;；、";
const END: &str = ".!?。！？";
const COMMA: &str = ",，、";

fn words(text: &str) -> impl Iterator<Item = &str> {
    text.split(|c: char| !c.is_alphanumeric())
        .filter(|s| !s.is_empty())
}

fn noise(word: &str) -> bool {
    matches!(
        word,
        "cough"
            | "coughs"
            | "coughing"
            | "coff"
            | "koff"
            | "cuff"
            | "calf"
            | "sneeze"
            | "sneezes"
            | "sneezing"
            | "achoo"
            | "ahem"
            | "咳嗽"
            | "阿嚏"
            | "啊嚏"
    ) || word.chars().all(|c| c == '咳')
}

fn tag_word(word: &str) -> bool {
    noise(word)
        || matches!(
            word,
            "clears"
                | "clearing"
                | "throat"
                | "laughs"
                | "laughing"
                | "laughter"
                | "sighs"
                | "sniffs"
                | "noise"
                | "inaudible"
                | "silence"
                | "笑"
                | "笑声"
                | "掌声"
                | "噪音"
                | "清嗓子"
        )
}

// Only matched, unnested tags made entirely of known sound words.
fn strip_tags(mut text: &str) -> Option<String> {
    let mut out = String::new();
    while let Some(i) = text.find(|c| "()[]（）【】".contains(c)) {
        out.push_str(&text[..i]);
        let first = text[i..].chars().next()?;
        let close = match first {
            '(' => ')',
            '[' => ']',
            '（' => '）',
            '【' => '】',
            _ => return None,
        };
        text = &text[i + first.len_utf8()..];
        let j = text.find(|c| "()[]（）【】".contains(c))?;
        let tag = text[..j].to_ascii_lowercase();
        if !text[j..].starts_with(close)
            || tag.chars().count() > 40
            || words(&tag).next().is_none()
            || !words(&tag).all(tag_word)
        {
            return None;
        }
        out.push(' ');
        text = &text[j + close.len_utf8()..];
    }
    out.push_str(text);
    Some(out)
}

fn without_noise(heard: &str) -> Option<String> {
    let stripped = strip_tags(heard)?;
    if words(&heard.to_ascii_lowercase())
        .all(|w| noise(w) || filler(w) || w.chars().all(|c| "呃嗯额".contains(c)))
    {
        return Some(String::new());
    }
    let mut rest = stripped.as_str();
    let mut kept = String::new();
    while !rest.is_empty() {
        let boundary = rest.find(|c| CLAUSE.contains(c)).unwrap_or(rest.len());
        let (clause, tail) = rest.split_at(boundary);
        let next = tail.trim_start_matches(|c| CLAUSE.contains(c));
        let lower = clause.to_ascii_lowercase();
        if words(&lower).next().is_none() || !words(&lower).all(noise) {
            kept.push_str(&rest[..rest.len() - next.len()]);
        }
        rest = next;
    }
    let kept = kept.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut text = kept
        .trim_start_matches(|c| c == ' ' || CLAUSE.contains(c))
        .to_owned();
    if text.ends_with(|c| ",，、;；".contains(c)) {
        text.pop();
        if let Some(c) = heard.chars().next_back().filter(|&c| END.contains(c)) {
            text.push(c);
        }
    }
    if heard.starts_with(|c: char| c.is_ascii_uppercase())
        && let Some(first) = text.get_mut(..1)
    {
        first.make_ascii_uppercase();
    }
    Some(text)
}

// Remove filler runs plus an optional comma on each side. A comma consumed
// by one match must not be consumed again by the next.
pub(crate) fn unfill(text: &str) -> String {
    let chars: Vec<_> = text.chars().collect();
    let mut out = Vec::new();
    let mut i = 0;
    let mut copied = 0;
    while i < chars.len() {
        let start = i;
        let matched = if "呃嗯".contains(chars[i]) {
            while i < chars.len() && "呃嗯".contains(chars[i]) {
                i += 1;
            }
            true
        } else if chars[i].is_ascii_alphanumeric() || chars[i] == '_' {
            while i < chars.len() && (chars[i].is_ascii_alphanumeric() || chars[i] == '_') {
                i += 1;
            }
            filler(
                &chars[start..i]
                    .iter()
                    .collect::<String>()
                    .to_ascii_lowercase(),
            )
        } else {
            i += 1;
            false
        };
        if !matched {
            continue;
        }
        let mut left = start;
        while left > copied && chars[left - 1] == ' ' {
            left -= 1;
        }
        left = if left > copied && COMMA.contains(chars[left - 1]) {
            left - 1
        } else {
            start
        };
        out.extend_from_slice(&chars[copied..left]);
        let mut right = i;
        while right < chars.len() && chars[right] == ' ' {
            right += 1;
        }
        if right < chars.len() && COMMA.contains(chars[right]) {
            i = right + 1;
        }
        copied = i;
    }
    out.extend_from_slice(&chars[copied..]);

    // Python collapses a period after a sentence end before normalizing spaces.
    let mut result = String::new();
    let mut i = 0;
    while i < out.len() {
        let c = out[i];
        i += 1;
        if END.contains(c) {
            let mut j = i;
            while j < out.len() && out[j] == ' ' {
                j += 1;
            }
            if out.get(j) == Some(&'。') || (j > i && out.get(j) == Some(&'.')) {
                i = j + 1;
            }
        }
        if c == ' ' && result.ends_with(' ') {
            continue;
        }
        if ",.!?，。！？".contains(c) && result.ends_with(' ') {
            result.pop();
        }
        result.push(c);
    }
    let trimmed = result
        .trim_start_matches(|c| " ,，、.。".contains(c))
        .trim_end_matches(|c| c == ' ' || COMMA.contains(c));
    if trimmed.is_empty() {
        text.to_owned()
    } else {
        trimmed.to_owned()
    }
}

pub struct Prepared {
    pub text: String,
    pub noise_removed: bool,
}

pub fn prepare(heard: &str, language: &str) -> Option<Prepared> {
    if heard.len() > 4096 || heard.contains("<asr_text>") || heard.chars().any(char::is_control) {
        return None;
    }
    match language {
        "en" if heard.is_ascii() => (),
        "zh" if heard
            .chars()
            .all(|c| han(c) || CLAUSE.contains(c) || " （）【】[]()".contains(c)) => {}
        _ => return None,
    }
    let raw = without_noise(heard)?;
    Some(Prepared {
        text: unfill(&raw),
        noise_removed: raw != heard,
    })
}
