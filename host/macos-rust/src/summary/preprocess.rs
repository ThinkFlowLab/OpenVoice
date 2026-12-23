use super::han;
use crate::translate::filler;

const CLAUSE: &str = ".!?。！？,，;；、";
const END: &str = ".!?。！？";
const COMMA: &str = ",，、";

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

/// The text to summarize: the transcript, already without noise, with
/// hesitations removed; `None` outside the supported subset.
pub fn prepare(raw: &str, language: &str) -> Option<String> {
    if raw.len() > 4096 || raw.contains("<asr_text>") || raw.chars().any(char::is_control) {
        return None;
    }
    match language {
        "en" if raw.is_ascii() => (),
        "zh" if raw
            .chars()
            .all(|c| han(c) || CLAUSE.contains(c) || " （）【】[]()".contains(c)) => {}
        _ => return None,
    }
    Some(unfill(raw))
}
