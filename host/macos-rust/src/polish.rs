// Conservative English subset of the neutral, no-context clean-up policy.
use crate::dictionary::Dictionary;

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
        && !next.is_some_and(|c| c.is_alphanumeric() || c == '_')
        && word.as_bytes()[0].is_ascii_uppercase()
        && word[1..].bytes().all(|b| b.is_ascii_lowercase())
    {
        t[..1].make_ascii_lowercase();
    }
    t
}

pub enum Action {
    Skip(&'static str),
    Clean,
}

fn hesitation(word: &str) -> bool {
    ["um", "uh", "ah", "erm", "hmm"].iter().any(|base| {
        word.strip_prefix(base)
            .is_some_and(|tail| tail.bytes().all(|b| b == base.as_bytes()[base.len() - 1]))
    })
}

// Repetition can trigger a review, but never authorizes a deletion.
fn repeated(words: &[&str]) -> bool {
    (1..=3).any(|n| words.len() >= 2 * n && words[..n] == words[n..2 * n])
}

pub fn action(raw: &str, language: &str) -> Action {
    if raw.is_empty() {
        return Action::Skip("polish_skipped_empty");
    }
    if raw.len() > 4096 || !raw.is_ascii() || language != "en" {
        return Action::Skip("polish_failed");
    }
    let lower = raw.to_ascii_lowercase();
    let words: Vec<_> = lower
        .split(|c: char| !c.is_ascii_alphanumeric() && c != '_')
        .filter(|s| !s.is_empty())
        .collect();
    for (i, &word) in words.iter().enumerate() {
        if hesitation(word)
            || matches!(
                word,
                "no" | "nope" | "not" | "sorry" | "actually" | "wait" | "rather" | "instead"
            )
            || matches!(
                words.get(i..i + 2),
                Some(
                    ["you", "know"]
                        | ["i", "mean"]
                        | ["make", "it" | "that"]
                        | ["scratch" | "change", "that"]
                )
            )
            || repeated(&words[i..])
        {
            return Action::Clean;
        }
    }
    Action::Skip("polish_not_needed")
}

// The word-level rules apply only to plain English words. For anything
// richer, prove that the retained suffix is intact, including whitespace.
fn plain_words(text: &str) -> bool {
    text.split(' ')
        .all(|word| !word.is_empty() && word.bytes().all(|c| c.is_ascii_alphabetic()))
}

fn after_hesitation(raw: &str) -> Option<&str> {
    let (first, rest) = raw.split_once(' ')?;
    let filler = first.strip_suffix(',').unwrap_or(first);
    hesitation(&filler.to_ascii_lowercase()).then_some(rest)
}

pub fn accepted(raw: &str, edit: &str) -> bool {
    if edit.is_empty()
        || !edit.is_ascii()
        || edit.len() > 4096
        || !raw.is_ascii()
        || raw.len() > 4096
    {
        return false;
    }

    if edit == raw {
        return raw.bytes().any(|b| b.is_ascii_alphanumeric());
    }
    // Compare the entire retained text. Even a single missing word can
    // reverse meaning, regardless of how much the two strings overlap.
    let suffix = after_hesitation(raw);
    let source = suffix.unwrap_or(raw);
    if suffix.is_some() {
        let mut words = 0;
        for word in source
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '\'' && c != '_')
            .filter(|s| !s.is_empty())
        {
            // Multiple hesitations may themselves be part of a repeated phrase.
            if hesitation(&word.to_ascii_lowercase()) {
                return false;
            }
            words += 1;
        }
        if words < 2 {
            return false;
        }
    }
    if plain_words(source) {
        let candidate = edit.strip_suffix('.').unwrap_or(edit);
        return source.eq_ignore_ascii_case(candidate);
    }

    // For punctuation or symbols, preserve spacing and symbol placement too.
    let Some(rest) = suffix else {
        return false;
    };
    let mut capitalized = rest.to_owned();
    capitalized[..1].make_ascii_uppercase();
    rest == edit || capitalized == edit
}

#[cfg(test)]
mod tests {
    use super::{accepted, literal};
    use crate::dictionary::Dictionary;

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

    #[test]
    fn repeat_guard_double_negation() {
        assert!(!accepted("I am not not going", "I am not going"));
    }

    #[test]
    fn repeat_guard_phrase() {
        assert!(!accepted(
            "turn left turn left then stop",
            "Turn left then stop."
        ));
    }

    #[test]
    fn repeat_guard_multiple_copies() {
        assert!(!accepted("go now go now go now go now", "Go now."));
    }

    #[test]
    fn repeat_guard_rejects_ambiguous_deletions() {
        assert!(!accepted("I I think so", "I think so."));
        assert!(!accepted("I do not I do not agree", "I do not agree."));
        assert!(!accepted("um I am not not going", "I am not going."));
        assert!(!accepted("um um hi there", "Um hi there."));
        assert!(!accepted("um go um go", "Go um go."));
        assert!(!accepted("we um should go", "We should go."));
        assert!(!accepted("um yes", "Yes."));
    }

    #[test]
    fn repeat_guard_control() {
        assert!(accepted("um hi there", "Hi there."));
        assert!(accepted("um I am not not going", "I am not not going."));
        assert!(accepted("I I think so", "I I think so."));
        assert!(accepted("go now go now", "go now go now"));
    }

    #[test]
    fn punctuation_guard_preserves_currency() {
        assert!(!accepted("Um, price is $50.", "Price is 50."));
    }

    #[test]
    fn punctuation_guard_preserves_operator_direction() {
        assert!(!accepted("Um, x > y.", "x < y."));
    }

    #[test]
    fn punctuation_guard_preserves_commas() {
        assert!(!accepted("Um, let's eat, Sam.", "Let's eat Sam."));
    }

    #[test]
    fn punctuation_guard_preserves_attachment() {
        assert!(!accepted("Um, pay $5 or 10.", "Pay 5 or $10."));
        assert!(!accepted("um pay $5 or 10.", "Pay 5 or $10."));
        assert!(!accepted("um stop, then go.", "Stop then, go."));
        assert!(!accepted("um check x > y now.", "Check x y > now."));
        assert!(!accepted("um compare -5 and 10.", "Compare 5 and -10."));
        assert!(!accepted("Um, a > b c.", "a b > c."));
        assert!(!accepted("Um, stop, then go.", "Stop then, go."));
        assert!(!accepted("Um, use -5 now.", "Use - 5 now."));
    }

    #[test]
    fn punctuation_guard_rejects_insertions_and_resegmentation() {
        assert!(!accepted("um hi there", "Hi, there."));
        assert!(!accepted("Um, take 1.5 mg.", "Take 1 5 mg."));
        assert!(!accepted("Um, send it.", "Send it!"));
        assert!(!accepted("Um, call Sam", "Call Sam?"));
        assert!(!accepted("Um, go, go now.", "Go now."));
    }

    #[test]
    fn punctuation_guard_keeps_supported_cleanup() {
        assert!(accepted("um hi there", "Hi there."));
        assert!(accepted(
            "Uh, can you check the build?",
            "Can you check the build?"
        ));
        assert!(accepted("Um, price is $50.", "Price is $50."));
    }
}
