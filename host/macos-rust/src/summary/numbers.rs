// Python's `prompts.numbers`: every number in a text as a value, so 1,500,
// 1500, fifteen hundred and 一千五 match and 2 million is not 2 billion. A
// summary may use no number its source lacks. Python mixes integers, exact
// at any size, with floats; `Value` keeps that difference, so the same
// numbers compare equal here as there.
use crate::noise::space;
use regex::Regex;
use std::sync::LazyLock;

/// A number as Python compares it: an integer by its exact digits, any
/// other value as its float.
#[derive(Clone, Debug, PartialEq)]
pub enum Key {
    Int(String),
    Float(u64),
}

impl Key {
    /// The fixture's form of a number: an integer's digits, or any other
    /// value as Python writes the float.
    #[cfg(test)]
    pub fn parse(text: &str) -> Key {
        if !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit()) {
            Key::Int(text.into())
        } else {
            Key::Float(text.parse::<f64>().unwrap().to_bits())
        }
    }
}

/// An integer or a float, with Python's arithmetic between the two.
#[derive(Clone, Copy, PartialEq)]
enum Num {
    I(u128),
    F(f64),
}

impl Num {
    fn f(self) -> f64 {
        match self {
            // Correctly rounded, as Python converts an int.
            Num::I(i) => i as f64,
            Num::F(f) => f,
        }
    }
    fn add(self, other: Num) -> Num {
        match (self, other) {
            (Num::I(a), Num::I(b)) => Num::I(a.saturating_add(b)),
            _ => Num::F(self.f() + other.f()),
        }
    }
    fn mul(self, other: Num) -> Num {
        match (self, other) {
            (Num::I(a), Num::I(b)) => Num::I(a.saturating_mul(b)),
            _ => Num::F(self.f() * other.f()),
        }
    }
    fn truthy(self) -> bool {
        self != Num::I(0) && self != Num::F(0.0)
    }
    fn or_one(self) -> Num {
        if self.truthy() { self } else { Num::I(1) }
    }
    fn key(self) -> Key {
        match self {
            Num::I(i) => Key::Int(i.to_string()),
            Num::F(f) => float_key(f),
        }
    }
}

/// A float equal to an integer compares as that integer, as in Python.
fn float_key(f: f64) -> Key {
    if !f.is_finite() || f.fract() != 0.0 {
        return Key::Float(f.to_bits());
    }
    // m * 2^e exactly, written out in decimal.
    let bits = f.to_bits();
    let exp = ((bits >> 52) & 0x7ff) as i32;
    let mut m = bits & ((1 << 52) - 1);
    if exp == 0 {
        return Key::Int("0".into());
    }
    m |= 1 << 52;
    let e = exp - 1075;
    if e <= 0 {
        return Key::Int((m >> -e).to_string());
    }
    // Little-endian base 10^9 digits, doubled e times.
    let mut digits = vec![(m % 1_000_000_000) as u32, (m / 1_000_000_000) as u32];
    for _ in 0..e {
        let mut carry = 0u64;
        for d in digits.iter_mut() {
            let v = *d as u64 * 2 + carry;
            *d = (v % 1_000_000_000) as u32;
            carry = v / 1_000_000_000;
        }
        if carry > 0 {
            digits.push(carry as u32);
        }
    }
    while digits.len() > 1 && digits.last() == Some(&0) {
        digits.pop();
    }
    let mut text = digits.last().unwrap().to_string();
    for d in digits.iter().rev().skip(1) {
        text += &format!("{d:09}");
    }
    Key::Int(text)
}

// Python's `\d` (Unicode decimal digits) and `\w`.
static DIGIT: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^\d$").unwrap());
static WORD_CHAR: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"^[\p{L}\p{N}_]$").unwrap());

fn digit(c: char) -> bool {
    DIGIT.is_match(c.encode_utf8(&mut [0; 4]))
}

pub(crate) fn word_char(c: char) -> bool {
    WORD_CHAR.is_match(c.encode_utf8(&mut [0; 4]))
}

/// A decimal digit's value: Unicode keeps each script's digits in order,
/// ten at a time from zero.
fn digit_value(c: char) -> u32 {
    let mut start = c as u32;
    while let Some(prev) = char::from_u32(start - 1).filter(|&p| digit(p)) {
        start = prev as u32;
    }
    (c as u32 - start) % 10
}

const SMALL: [&str; 20] = [
    "zero",
    "one",
    "two",
    "three",
    "four",
    "five",
    "six",
    "seven",
    "eight",
    "nine",
    "ten",
    "eleven",
    "twelve",
    "thirteen",
    "fourteen",
    "fifteen",
    "sixteen",
    "seventeen",
    "eighteen",
    "nineteen",
];
const TENS: [&str; 8] = [
    "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
];
const ORDINAL: [&str; 19] = [
    "first",
    "second",
    "third",
    "fourth",
    "fifth",
    "sixth",
    "seventh",
    "eighth",
    "ninth",
    "tenth",
    "eleventh",
    "twelfth",
    "thirteenth",
    "fourteenth",
    "fifteenth",
    "sixteenth",
    "seventeenth",
    "eighteenth",
    "nineteenth",
];

fn unit(word: &str) -> Option<u128> {
    // Python's UNITS: the small numbers, then the ordinals, which win.
    if let Some(i) = ORDINAL.iter().position(|&w| w == word) {
        return Some(i as u128 + 1);
    }
    SMALL.iter().position(|&w| w == word).map(|i| i as u128)
}

fn tens(word: &str) -> Option<u128> {
    TENS.iter()
        .position(|&w| w == word || format!("{}ieth", &w[..w.len() - 1]) == word)
        .map(|i| 20 + 10 * i as u128)
}

/// Python's SCALE, for ASCII words and for the Han units.
fn scale(word: &str) -> Option<Num> {
    Some(match word {
        "hundred" | "百" => Num::I(100),
        "dozen" => Num::I(12),
        "thousand" | "千" => Num::F(1e3),
        "million" => Num::F(1e6),
        "billion" => Num::F(1e9),
        "万" => Num::F(1e4),
        "亿" => Num::F(1e8),
        _ => return None,
    })
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Unit,
    Tens,
    Scale,
}

/// Python's `english_numbers`.
fn english(s: &str, found: &mut Vec<Key>) {
    let lower: Vec<char> = s.to_lowercase().chars().collect();
    let az = |c: char| c.is_ascii_lowercase();
    // A hyphen between letters is a space: "twenty-five".
    let joined: Vec<char> = (0..lower.len())
        .map(|i| {
            let c = lower[i];
            if c == '-' && i > 0 && az(lower[i - 1]) && lower.get(i + 1).is_some_and(|&n| az(n)) {
                ' '
            } else {
                c
            }
        })
        .collect();
    let mut tokens: Vec<String> = Vec::new();
    let mut i = 0;
    while i < joined.len() {
        let c = joined[i];
        if az(c) {
            let start = i;
            while i < joined.len() && az(joined[i]) {
                i += 1;
            }
            tokens.push(joined[start..i].iter().collect());
        } else {
            if !space(c) {
                tokens.push(c.to_string());
            }
            i += 1;
        }
    }
    tokens.push(".".into());
    let (mut total, mut current) = (Num::I(0), Num::I(0));
    let mut last: Option<Kind> = None;
    for i in 0..tokens.len() {
        let word = tokens[i].as_str();
        let mut kind = if unit(word).is_some() {
            Some(Kind::Unit)
        } else if tens(word).is_some() {
            Some(Kind::Tens)
        } else if word.is_ascii() && scale(word).is_some() {
            Some(Kind::Scale)
        } else {
            None
        };
        if kind == Some(Kind::Scale) && last.is_none() && (i == 0 || tokens[i - 1] != "a") {
            kind = None; // "2 million": the digits are read in numbers()
        }
        if kind.is_none() && word == "a" && scale(&tokens[i + 1]).is_some() {
            continue; // "a hundred", "a dozen"
        }
        let joins = last.is_none()
            || last == Some(Kind::Scale)
            || (last == Some(Kind::Tens) && kind == Some(Kind::Unit) && unit(word).unwrap() < 10)
            || (kind == Some(Kind::Scale) && matches!(last, Some(Kind::Unit | Kind::Tens)));
        if (kind.is_some() && !joins)
            || (kind.is_none() && !(word == "and" && last == Some(Kind::Scale)))
        {
            if last.is_some() {
                found.push(total.add(current).key());
            }
            (total, current, last) = (Num::I(0), Num::I(0), None);
        }
        match kind {
            Some(Kind::Unit) => {
                current = current.add(Num::I(unit(word).unwrap()));
                last = kind;
            }
            Some(Kind::Tens) => {
                current = current.add(Num::I(tens(word).unwrap()));
                last = kind;
            }
            Some(Kind::Scale) => {
                let s = scale(word).unwrap();
                if s.f() < 1000.0 {
                    current = current.or_one().mul(s);
                } else {
                    total = total.add(current.or_one().mul(s));
                    current = Num::I(0);
                }
                last = kind;
            }
            None => (),
        }
    }
}

fn han_digit(c: char) -> Option<u128> {
    "零〇一二两三四五六七八九"
        .chars()
        .position(|d| d == c)
        .map(|i| [0, 0, 1, 2, 2, 3, 4, 5, 6, 7, 8, 9][i])
}

fn han_unit(c: char) -> Option<u128> {
    match c {
        '十' => Some(10),
        '百' => Some(100),
        '千' => Some(1000),
        _ => None,
    }
}

/// Python's `han_number`: 十五万 150000, 一千五 1500, 二零二六 2026.
fn han(run: &[char]) -> Key {
    if !run
        .iter()
        .any(|&c| han_unit(c).is_some() || c == '万' || c == '亿')
    {
        let digits: String = run
            .iter()
            .map(|&c| char::from(b'0' + han_digit(c).unwrap() as u8))
            .collect();
        let digits = digits.trim_start_matches('0');
        return Key::Int(if digits.is_empty() {
            "0".into()
        } else {
            digits.into()
        });
    }
    let (mut total, mut section, mut digit) = (Num::I(0), Num::I(0), Num::I(0));
    let mut unit = Num::I(1);
    let mut after_unit = false;
    for &c in run {
        if let Some(d) = han_digit(c) {
            digit = Num::I(d);
            after_unit = after_unit && c != '零' && c != '〇';
            continue;
        }
        if let Some(u) = han_unit(c) {
            section = section.add(digit.or_one().mul(Num::I(u)));
            digit = Num::I(0);
        } else if c == '万' {
            total = total.add(section.add(digit).mul(Num::I(10000)));
            (section, digit) = (Num::I(0), Num::I(0));
        } else {
            total = total.add(section).add(digit).mul(Num::F(1e8));
            (section, digit) = (Num::I(0), Num::I(0));
        }
        unit = scale(&c.to_string()).unwrap_or_else(|| Num::I(han_unit(c).unwrap()));
        after_unit = true;
    }
    if digit.truthy() && after_unit && unit.f() >= 100.0 {
        digit = digit.mul(Num::F(unit.f() / 10.0));
    }
    total.add(section).add(digit).key()
}

static DIGITS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)(\d+(?:\.\d+)?)[\s\x1c-\x1f]*(hundred|thousand|million|billion|dozen|百|千|万|亿)?",
    )
    .unwrap()
});
static HAN_RUN: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[零〇一二两三四五六七八九十百千万亿]+").unwrap());

/// Whether "half" stands as a word: Python's `\bhalf\b`, any case.
fn has_half(s: &str) -> bool {
    let chars: Vec<char> = s.chars().collect();
    (0..chars.len().saturating_sub(3)).any(|i| {
        chars[i..i + 4]
            .iter()
            .zip("half".chars())
            .all(|(&c, h)| c.to_ascii_lowercase() == h)
            && (i == 0 || !word_char(chars[i - 1]))
            && chars.get(i + 4).is_none_or(|&c| !word_char(c))
    })
}

/// Every number in `s`, each once.
pub fn numbers(s: &str) -> Vec<Key> {
    // 1,500 is 1500: a comma between a digit and exactly three digits.
    let chars: Vec<char> = s.chars().collect();
    let s: String = (0..chars.len())
        .filter(|&i| {
            !(chars[i] == ','
                && i > 0
                && digit(chars[i - 1])
                && i + 3 < chars.len()
                && chars[i + 1..i + 4].iter().all(|&c| digit(c))
                && chars.get(i + 4).is_none_or(|&c| !digit(c)))
        })
        .map(|i| chars[i])
        .collect();
    let mut found = Vec::new();
    for m in DIGITS.captures_iter(&s) {
        let ascii: String = m[1]
            .chars()
            .map(|c| {
                if c == '.' {
                    c
                } else {
                    char::from(b'0' + digit_value(c) as u8)
                }
            })
            .collect();
        let value = ascii.parse::<f64>().unwrap();
        let by = m
            .get(2)
            .and_then(|g| scale(&g.as_str().to_lowercase()))
            .unwrap_or(Num::I(1));
        found.push(Num::F(value).mul(by).key());
    }
    if s.contains('半') || has_half(&s) {
        found.push(Key::Int("30".into())); // 三点半, half past three: 3:30
    }
    english(&s, &mut found);
    for m in HAN_RUN.find_iter(&s) {
        found.push(han(&m.as_str().chars().collect::<Vec<_>>()));
    }
    let mut unique = Vec::new();
    for key in found {
        if !unique.contains(&key) {
            unique.push(key);
        }
    }
    unique
}
