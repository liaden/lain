//! Which pattern matches of a scan are secrets, decided in 1 call per scan.
//! `Sensitivity::Regions` used to walk every match in Ruby; the rules it
//! walked by are here, and the regexes they read arrive from Ruby through the
//! same translation as the shapes, so the Ruby constants stay their one
//! source.
//!
//! Each shape has a [`Role`]. A match of a valued shape is its `value` group;
//! a match of any other content shape is its whole span unless it reads as an
//! assignment, when only a value the rules qualify is kept, unquoted.
//!
//! The entropy judgements (`high`, `predictable`, `secret_shaped`) live here
//! too, since the decision reads them; Ruby asks them of a token directly, and
//! asks `hinted` of every token a hinting name's value holds in 1 batch.
//! Every token is read as bytes: the decision only ever sees BINARY slices, and
//! a token from any other caller reaches a length, an entropy or a path rule
//! only when it is ASCII, where a byte is a character.
//!
//! A regex that cannot finish answers on the masking side: the whole match is
//! kept, a token is high and not predictable.

use super::{CompileError, Hit, Limits, Scan, Set};
use crate::entropy::{alphabet_run, byte_width, shannon};
use crate::nogvl::{Cancel, Halted};
use fancy_regex::Regex;

/// What the decision does with a shape's matches.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    /// Read by Ruby (the entropy arm, the public and checksum spans), never decided.
    Unjudged,
    /// The `value` group, as it stands.
    Value,
    /// The `value` group, only when it is real: no reference, and of substance.
    CheckedValue,
    /// The whole match, or each assignment reading's value that qualifies.
    Match,
    /// As [`Role::Match`], but a reading qualifies only by its value's shape.
    ShapedMatch,
}

/// The numbers the entropy rules compare against.
#[derive(Debug, Clone, Copy)]
pub struct Bars {
    pub hex_entropy: f64,
    pub hex_length: usize,
    pub base64_entropy: f64,
    pub base64_length: usize,
    pub substance_length: usize,
    pub identifier_words: usize,
    pub identifier_word_length: usize,
    pub identifier_digit_share: usize,
    pub hinted_length: usize,
    pub hinted_entropy: f64,
    pub hinted_hex_entropy: f64,
}

/// 1 decided span of the scanned bytes, named by the shape that found it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    pub start: usize,
    pub end: usize,
    pub shape: usize,
}

/// A scan of a set with another number of shapes than the decider has roles.
#[derive(Debug, thiserror::Error)]
#[error("the decider has {roles} roles, the scan's set {shapes} shapes")]
pub struct Misaligned {
    roles: usize,
    shapes: usize,
}

/// Which entropy bar a hinted token is held to, by the characters it mixes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Mix {
    /// Hex with a letter: 1 letter case, so it cannot mix the classes.
    Hex,
    /// Every hinted class at once.
    Classes,
    /// Neither, which no entropy clears.
    Lacking,
}

/// A decision regex that could not finish.
#[derive(Debug)]
struct Overrun;

type Judged = Result<bool, Overrun>;

/// Bytes a segment of a camel-case name splits at.
const CAMEL_SEPARATORS: &[u8] = b"-_.";

/// The rules, compiled once.
#[derive(Debug)]
struct Rules {
    assignments: Vec<Regex>,
    reference: Regex,
    name_hint: Regex,
    key_suffix: Regex,
    key_value: Regex,
    secret_naming: Regex,
    ordinary_value: Regex,
    substance: Regex,
    call_value: Regex,
    issuers: Vec<Regex>,
    hex: Regex,
    base64: Regex,
    word_segment: Regex,
    real_word: Regex,
    camel_piece: Regex,
    identifier_run: Regex,
    word_hex: Regex,
    tmpname: Regex,
    digest_hex: Regex,
    hinted_hex: Regex,
    hinted_classes: Vec<Regex>,
    content_addressed: Vec<Vec<Regex>>,
}

/// The decision, compiled once and reused for every scan. Its roles are read
/// by shape index, so it judges only scans of the set it was built beside.
#[derive(Debug)]
pub struct Decider {
    roles: Vec<Role>,
    rules: Rules,
    bars: Bars,
}

/// The sources given under `key`, compiled, 1 list per entry of that key.
struct Sources<'a> {
    entries: &'a [(String, Vec<String>)],
    limit: usize,
}

impl Sources<'_> {
    fn lists(&self, key: &str) -> Result<Vec<Vec<Regex>>, CompileError> {
        self.entries
            .iter()
            .filter(|(name, _)| name == key)
            .map(|(_, sources)| {
                sources
                    .iter()
                    .map(|source| {
                        super::build(source, self.limit).map_err(|reason| CompileError {
                            name: key.to_string(),
                            reason,
                        })
                    })
                    .collect()
            })
            .collect()
    }

    fn list(&self, key: &str) -> Result<Vec<Regex>, CompileError> {
        let mut lists = self.lists(key)?;
        if lists.len() == 1 {
            Ok(lists.remove(0))
        } else {
            Err(CompileError {
                name: key.to_string(),
                reason: format!("given {} times, not once", lists.len()),
            })
        }
    }

    fn one(&self, key: &str) -> Result<Regex, CompileError> {
        let mut list = self.list(key)?;
        if list.len() == 1 {
            Ok(list.remove(0))
        } else {
            Err(CompileError {
                name: key.to_string(),
                reason: format!("{} sources, not 1", list.len()),
            })
        }
    }

    fn rules(&self) -> Result<Rules, CompileError> {
        Ok(Rules {
            assignments: self.list("assignment")?,
            reference: self.one("reference")?,
            name_hint: self.one("name hint")?,
            key_suffix: self.one("key suffix")?,
            key_value: self.one("key value")?,
            secret_naming: self.one("secret naming")?,
            ordinary_value: self.one("ordinary value")?,
            substance: self.one("substance")?,
            call_value: self.one("call value")?,
            issuers: self.list("issuer")?,
            hex: self.one("hex")?,
            base64: self.one("base64")?,
            word_segment: self.one("word segment")?,
            real_word: self.one("real word")?,
            camel_piece: self.one("camel piece")?,
            identifier_run: self.one("identifier run")?,
            word_hex: self.one("word hex")?,
            tmpname: self.one("tmpname")?,
            digest_hex: self.one("digest hex")?,
            hinted_hex: self.one("hinted hex")?,
            hinted_classes: self.list("hinted class")?,
            content_addressed: self.lists("content addressed")?,
        })
    }
}

fn is(regex: &Regex, bytes: &[u8]) -> Judged {
    regex.is_match(bytes).map_err(|_| Overrun)
}

/// The quotes and the whitespace around a value are the file's syntax, not
/// the secret: Ruby's `strip` (NUL counts), then 1 `"` and 1 `'` off each end.
fn unquote(value: &[u8]) -> &[u8] {
    let blank = |byte: &u8| matches!(byte, 0 | b'\t' | b'\n' | 0x0b | 0x0c | b'\r' | b' ');
    let from = value.iter().position(|b| !blank(b)).unwrap_or(value.len());
    let to = value
        .iter()
        .rposition(|b| !blank(b))
        .map_or(from, |at| at + 1);
    let mut token = &value[from..to];
    for quote in [b"\"", b"'"] {
        token = token.strip_prefix(quote).unwrap_or(token);
        token = token.strip_suffix(quote).unwrap_or(token);
    }
    token
}

/// Where `needle` first occurs in `haystack`, as Ruby's `byteindex` finds it.
fn first_at(haystack: &[u8], needle: &[u8]) -> usize {
    haystack
        .windows(needle.len().max(1))
        .position(|window| window.starts_with(needle))
        .unwrap_or(0)
}

/// Ruby's `split(separator).reject(&:empty?)`.
fn pieces<'a>(bytes: &'a [u8], separator: &[u8]) -> Vec<&'a [u8]> {
    let mut found = Vec::new();
    let mut rest = bytes;
    while let Some(at) = rest.windows(separator.len()).position(|w| w == separator) {
        found.push(&rest[..at]);
        rest = &rest[at + separator.len()..];
    }
    found.push(rest);
    found.retain(|piece| !piece.is_empty());
    found
}

/// Whether a span lies wholly inside a checksum field. An empty span never
/// does, as Ruby's `Range#cover?` answers for one.
fn covered(start: usize, end: usize, fields: &[(usize, usize)]) -> bool {
    start < end && fields.iter().any(|&(from, to)| from <= start && end <= to)
}

impl Decider {
    /// Compiles the rules given as `(key, sources)` entries; `content
    /// addressed` may repeat, 1 entry per layout, and every other key is
    /// given once.
    ///
    /// # Errors
    ///
    /// [`CompileError`] naming the first key that is missing, repeated or
    /// does not compile.
    pub fn compile(
        roles: Vec<Role>,
        rules: &[(String, Vec<String>)],
        bars: Bars,
    ) -> Result<Self, CompileError> {
        Self::compile_with(roles, rules, bars, Limits::DEFAULT.retry)
    }

    fn compile_with(
        roles: Vec<Role>,
        rules: &[(String, Vec<String>)],
        bars: Bars,
        limit: usize,
    ) -> Result<Self, CompileError> {
        let rules = Sources {
            entries: rules,
            limit,
        }
        .rules()?;
        Ok(Self { roles, rules, bars })
    }

    /// Whether `set` has the shapes this decider has roles for. A decider
    /// judges only scans of the set it was built beside; any other set's
    /// indexes name other shapes.
    ///
    /// # Errors
    ///
    /// [`Misaligned`] when `set` has another number of shapes than the roles.
    pub fn aligned(&self, set: &Set) -> Result<(), Misaligned> {
        if set.shapes.len() == self.roles.len() {
            Ok(())
        } else {
            Err(Misaligned {
                roles: self.roles.len(),
                shapes: set.shapes.len(),
            })
        }
    }

    /// Every match of `scan` a pattern names a secret by, in the scan's order:
    /// shape by shape, each shape's in text order. `set` is the one the scan
    /// ran, already [`Decider::aligned`]. `cancel` is read before every match.
    ///
    /// # Errors
    ///
    /// [`Halted`] once `cancel` is raised.
    pub fn decide_until(
        &self,
        set: &Set,
        scan: &Scan,
        text: &[u8],
        fields: &[(usize, usize)],
        cancel: &Cancel<'_>,
    ) -> Result<Vec<Candidate>, Halted> {
        let mut decided = Vec::new();
        for hit in &scan.matches {
            cancel.check()?;
            match self.hit(set, hit, text, fields) {
                Ok(found) => decided.extend(found),
                Err(Overrun) => decided.push(Candidate {
                    start: hit.start,
                    end: hit.end,
                    shape: hit.shape,
                }),
            }
        }
        Ok(decided)
    }

    fn hit(
        &self,
        set: &Set,
        hit: &Hit,
        text: &[u8],
        fields: &[(usize, usize)],
    ) -> Result<Vec<Candidate>, Overrun> {
        let role = self.roles[hit.shape];
        let at = |start: usize, end: usize| Candidate {
            start,
            end,
            shape: hit.shape,
        };
        match role {
            Role::Unjudged => Ok(Vec::new()),
            Role::Value | Role::CheckedValue => {
                let Some(value) = hit
                    .groups
                    .iter()
                    .find(|span| set.group_name(hit.shape, span.group) == "value")
                else {
                    return Ok(vec![at(hit.start, hit.end)]);
                };
                let kept = role == Role::Value || self.real_value(&text[value.start..value.end])?;
                Ok(if kept {
                    vec![at(value.start, value.end)]
                } else {
                    Vec::new()
                })
            }
            Role::Match | Role::ShapedMatch => {
                let whole = &text[hit.start..hit.end];
                let mut readings = Vec::new();
                for assignment in &self.rules.assignments {
                    if let Some(found) = assignment.captures(whole).map_err(|_| Overrun)? {
                        readings.push(found);
                    }
                }
                if readings.is_empty() {
                    return Ok(vec![at(hit.start, hit.end)]);
                }
                let mut kept = Vec::new();
                for reading in readings {
                    let (Some(key), Some(separator), Some(value)) = (
                        reading.name("key"),
                        reading.name("separator"),
                        reading.name("value"),
                    ) else {
                        return Err(Overrun);
                    };
                    let value_bytes = value.as_bytes();
                    if self.reference(value_bytes)? {
                        continue;
                    }
                    let emitted = unquote(value_bytes);
                    let start = hit.start + value.start() + first_at(value_bytes, emitted);
                    let end = start + emitted.len();
                    let shaped = !covered(start, end, fields);
                    let assignment = Assignment {
                        key: key.as_bytes(),
                        separator: separator.as_bytes(),
                        value: value_bytes,
                    };
                    if self.qualifies(role, &assignment, shaped)? {
                        kept.push(at(start, end));
                    }
                }
                Ok(kept)
            }
        }
    }

    /// `shaped` is false for a value inside a checksum field, which its shape
    /// alone no longer qualifies.
    fn qualifies(&self, role: Role, assignment: &Assignment<'_>, shaped: bool) -> Judged {
        let value = assignment.value;
        let value_shaped = shaped && self.shaped(value, false, &[])?;
        if role == Role::ShapedMatch {
            return Ok(value_shaped);
        }
        Ok((self.hinted(assignment)?
            && self.substantial(value)?
            && !self.ordinary(assignment.key, value)?
            && !is(&self.rules.call_value, value)?)
            || value_shaped)
    }

    /// The `_KEY` hint needs a glued `=`, as a shell needs it and a Ruby
    /// constant is not written.
    fn hinted(&self, assignment: &Assignment<'_>) -> Judged {
        Ok(is(&self.rules.name_hint, assignment.key)?
            || (is(&self.rules.key_suffix, assignment.key)?
                && assignment.separator == b"="
                && is(&self.rules.key_value, unquote(assignment.value))?))
    }

    fn ordinary(&self, key: &[u8], value: &[u8]) -> Judged {
        Ok(!is(&self.rules.secret_naming, key)? && is(&self.rules.ordinary_value, unquote(value))?)
    }

    fn substantial(&self, value: &[u8]) -> Judged {
        let token = unquote(value);
        Ok(token.len() >= self.bars.substance_length && is(&self.rules.substance, token)?)
    }

    fn reference(&self, value: &[u8]) -> Judged {
        is(&self.rules.reference, unquote(value))
    }

    fn real_value(&self, value: &[u8]) -> Judged {
        Ok(!self.reference(value)? && self.substantial(value)?)
    }

    /// Whether `value`, unquoted, is an issuer's shape or a high-entropy
    /// token nothing makes predictable. A path segment equal to one of
    /// `root_segments`, the project root's own, is judged a word: the root names the
    /// checkout every command works in, and 1 segment that is not a word
    /// (`acme-X7`) would otherwise mask every path through it.
    #[must_use]
    pub fn secret_shaped(&self, value: &[u8], hinted: bool, root_segments: &[&[u8]]) -> bool {
        self.shaped(value, hinted, root_segments).unwrap_or(true)
    }

    /// Whether `token` is random enough to be a secret.
    #[must_use]
    pub fn high(&self, token: &[u8]) -> bool {
        self.high_judged(token, &[]).unwrap_or(true)
    }

    /// Whether `token` is varied but wholly predictable. `hinted` is true when
    /// a name beside the token hints at a secret, the evidence a
    /// digest-width run otherwise lacks.
    #[must_use]
    pub fn predictable(&self, token: &[u8], hinted: bool) -> bool {
        self.predictable_judged(token, hinted, &[]).unwrap_or(false)
    }

    /// Whether `token`, held by a name that hints at a connection string, is
    /// random enough to list on a lower bar than an unhinted token's. A token
    /// with a byte above ASCII, or a `/`, is never one.
    #[must_use]
    pub fn hinted_token(&self, token: &[u8]) -> bool {
        self.hinted_judged(token).unwrap_or(true)
    }

    fn hinted_judged(&self, token: &[u8]) -> Judged {
        if !token.is_ascii() || token.contains(&b'/') || token.len() < self.bars.hinted_length {
            return Ok(false);
        }
        if self.predictable_judged(token, true, &[])? {
            return Ok(false);
        }
        Ok(self.clears(self.mix(token)?, shannon(token, byte_width)))
    }

    fn mix(&self, token: &[u8]) -> Result<Mix, Overrun> {
        if is(&self.rules.hinted_hex, token)? {
            return Ok(Mix::Hex);
        }
        for class in &self.rules.hinted_classes {
            if !is(class, token)? {
                return Ok(Mix::Lacking);
            }
        }
        Ok(Mix::Classes)
    }

    fn clears(&self, mix: Mix, bits: f64) -> bool {
        match mix {
            Mix::Hex => bits >= self.bars.hinted_hex_entropy,
            Mix::Classes => bits >= self.bars.hinted_entropy,
            Mix::Lacking => false,
        }
    }

    fn shaped(&self, value: &[u8], hinted: bool, root_segments: &[&[u8]]) -> Judged {
        let token = unquote(value);
        for issuer in &self.rules.issuers {
            if is(issuer, token)? {
                return Ok(true);
            }
        }
        Ok(self.high_judged(token, root_segments)?
            && !self.predictable_judged(token, hinted, root_segments)?)
    }

    fn high_judged(&self, token: &[u8], root_segments: &[&[u8]]) -> Judged {
        let bits = || shannon(token, byte_width);
        if is(&self.rules.hex, token)? {
            return Ok(token.len() >= self.bars.hex_length && bits() >= self.bars.hex_entropy);
        }
        Ok(token.len() >= self.bars.base64_length
            && is(&self.rules.base64, token)?
            && bits() >= self.bars.base64_entropy
            && !self.predictable_path(token, root_segments)?)
    }

    fn predictable_judged(&self, token: &[u8], hinted: bool, root_segments: &[&[u8]]) -> Judged {
        Ok(self.predictable_path(token, root_segments)?
            || self.identifier(token)?
            || alphabet_run(token)
            || (!hinted && is(&self.rules.digest_hex, token)?))
    }

    /// A name the identifier rule reads whole: it needs words among its parts, and parts of
    /// letters and digits that outnumber them mark a random key cut by underscores.
    fn identifier(&self, token: &[u8]) -> Judged {
        if !is(&self.rules.identifier_run, token)? {
            return Ok(false);
        }
        let parts = pieces(token, b"_");
        if parts.len() < 3 {
            return Ok(true);
        }
        let words = parts
            .iter()
            .filter(|part| {
                part.len() >= self.bars.identifier_word_length
                    && part.iter().all(u8::is_ascii_alphabetic)
            })
            .count();
        let digits = parts
            .iter()
            .filter(|part| part.iter().any(u8::is_ascii_digit))
            .count();
        Ok(words >= self.bars.identifier_words
            && digits * 100 <= parts.len() * self.bars.identifier_digit_share)
    }

    fn predictable_path(&self, token: &[u8], root_segments: &[&[u8]]) -> Judged {
        let segments = pieces(token, b"/");
        if segments.len() < 2 {
            return Ok(false);
        }
        for index in 0..segments.len() {
            if !(root_segments.contains(&segments[index])
                || self.word_segment(segments[index])?
                || self.addressed_at(&segments, index)?)
            {
                return Ok(false);
            }
        }
        Ok(true)
    }

    fn word_segment(&self, segment: &[u8]) -> Judged {
        Ok(
            (is(&self.rules.word_segment, segment)? && !self.high_judged(segment, &[])?)
                || is(&self.rules.word_hex, segment)?
                || self.camel_name(segment)?
                || self.tmpname(segment)?,
        )
    }

    /// A temporary directory's prefix is the caller's, so it is judged as words.
    fn tmpname(&self, segment: &[u8]) -> Judged {
        let Some(found) = self.rules.tmpname.captures(segment).map_err(|_| Overrun)? else {
            return Ok(false);
        };
        let prefix = found.name("prefix").map_or(&b""[..], |m| m.as_bytes());
        Ok(prefix.is_empty() || self.word_segment(prefix)?)
    }

    fn camel_name(&self, segment: &[u8]) -> Judged {
        if !is(&self.rules.real_word, segment)? {
            return Ok(false);
        }
        for piece in segment
            .split(|byte| CAMEL_SEPARATORS.contains(byte))
            .filter(|piece| !piece.is_empty())
        {
            if !is(&self.rules.camel_piece, piece)? {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// A hash segment counts only in its place in a layout's run.
    fn addressed_at(&self, segments: &[&[u8]], index: usize) -> Judged {
        for layout in &self.rules.content_addressed {
            for (offset, shape) in layout.iter().enumerate() {
                if is(shape, segments[index])?
                    && index >= offset
                    && index - offset + layout.len() <= segments.len()
                    && self.addressed_run(&segments[index - offset..], layout)?
                {
                    return Ok(true);
                }
            }
        }
        Ok(false)
    }

    fn addressed_run(&self, segments: &[&[u8]], layout: &[Regex]) -> Judged {
        for (segment, shape) in segments.iter().zip(layout) {
            if !self.addressed(segment, shape)? {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// A `name` group is the part a person chose, so it is judged as words.
    fn addressed(&self, segment: &[u8], shape: &Regex) -> Judged {
        if shape.capture_names().all(|name| name.is_none()) {
            return is(shape, segment);
        }
        let Some(found) = shape.captures(segment).map_err(|_| Overrun)? else {
            return Ok(false);
        };
        let name = found.name("name").map_or(&b""[..], |m| m.as_bytes());
        for word in pieces(name, b"--") {
            if !self.word_segment(word)? {
                return Ok(false);
            }
        }
        Ok(true)
    }
}

/// 1 reading of a match as `key separator value`.
struct Assignment<'a> {
    key: &'a [u8],
    separator: &'a [u8],
    value: &'a [u8],
}

/// The `Lain::Ext::Regions::Decider` binding: `Regions.decider` compiles the
/// rules in 1 crossing, and `#decide` decides a whole scan in 1 more.
#[cfg(not(test))]
pub mod ffi {
    use super::{Bars, Decider as Decision, Role};
    use crate::ffi::{int, lookup_error};
    use crate::nogvl::{Cancel, without_gvl_when};
    use crate::read_bytes::read_bytes;
    use crate::read_text::read_text;
    use crate::regions::HOLD_BELOW;
    use crate::regions::ffi::Scan;
    use magnus::{
        DataTypeFunctions, Error, Float, Integer, RArray, RHash, RModule, RString, Ruby, TypedData,
        Value, function, method, prelude::*, typed_data::Obj,
    };
    use std::sync::Arc;

    /// A frozen compiled decision, `Ractor.shareable?`.
    ///
    /// The audit behind `frozen_shareable` is the shape set's: fancy-regex
    /// `Regex` values, whose search caches change no answer, beside plain
    /// roles and numbers, and no Ruby object.
    #[derive(TypedData)]
    #[magnus(
        class = "Lain::Ext::Regions::Decider",
        free_immediately,
        frozen_shareable
    )]
    pub struct Decider {
        inner: Arc<Decision>,
    }

    impl DataTypeFunctions for Decider {}

    fn refused(ruby: &Ruby, what: &str) -> Error {
        Error::new(
            ruby.exception_type_error(),
            format!("the decider needs {what}"),
        )
    }

    fn role(ruby: &Ruby, name: &str) -> Result<Role, Error> {
        match name {
            "unjudged" => Ok(Role::Unjudged),
            "value" => Ok(Role::Value),
            "checked value" => Ok(Role::CheckedValue),
            "match" => Ok(Role::Match),
            "shaped match" => Ok(Role::ShapedMatch),
            _ => Err(Error::new(
                ruby.exception_arg_error(),
                format!("no decision role is named {name:?}"),
            )),
        }
    }

    fn strings(ruby: &Ruby, list: Value, what: &str) -> Result<Vec<RString>, Error> {
        RArray::from_value(list)
            .and_then(|list| list.into_iter().map(RString::from_value).collect())
            .ok_or_else(|| refused(ruby, what))
    }

    fn number(ruby: &Ruby, bars: RHash, key: &str) -> Result<Value, Error> {
        bars.get(key)
            .ok_or_else(|| refused(ruby, &format!("the bar {key:?}")))
    }

    fn float(ruby: &Ruby, bars: RHash, key: &str) -> Result<f64, Error> {
        Float::from_value(number(ruby, bars, key)?)
            .map(Float::to_f64)
            .ok_or_else(|| refused(ruby, &format!("the bar {key:?} as a Float")))
    }

    fn length(ruby: &Ruby, bars: RHash, key: &str) -> Result<usize, Error> {
        Integer::from_value(number(ruby, bars, key)?)
            .and_then(|count| count.to_usize().ok())
            .ok_or_else(|| refused(ruby, &format!("the bar {key:?} as an Integer")))
    }

    /// `Lain::Ext::Regions.decider(roles, rules, bars)` -> a frozen `Decider`.
    /// `roles` names 1 role per shape index of the set it will decide; `rules`
    /// is `[[key, [source, ...]], ...]`; `bars` holds the entropy and length
    /// floors by name. Every Ruby value is read before a regex is compiled.
    fn decider(
        ruby: &Ruby,
        roles: Value,
        rules: RArray,
        bars: RHash,
    ) -> Result<Obj<Decider>, Error> {
        let bars = Bars {
            hex_entropy: float(ruby, bars, "hex_entropy")?,
            hex_length: length(ruby, bars, "hex_length")?,
            base64_entropy: float(ruby, bars, "base64_entropy")?,
            base64_length: length(ruby, bars, "base64_length")?,
            substance_length: length(ruby, bars, "substance_length")?,
            identifier_words: length(ruby, bars, "identifier_words")?,
            identifier_word_length: length(ruby, bars, "identifier_word_length")?,
            identifier_digit_share: length(ruby, bars, "identifier_digit_share")?,
            hinted_length: length(ruby, bars, "hinted_length")?,
            hinted_entropy: float(ruby, bars, "hinted_entropy")?,
            hinted_hex_entropy: float(ruby, bars, "hinted_hex_entropy")?,
        };
        let role_names = strings(ruby, roles, "a role name per shape")?;
        let entries = rules
            .into_iter()
            .map(|entry| {
                let pair = RArray::from_value(entry)
                    .filter(|pair| pair.len() == 2)
                    .ok_or_else(|| refused(ruby, "each rule as a key and its sources"))?;
                let key = RString::from_value(pair.entry::<Value>(0)?)
                    .ok_or_else(|| refused(ruby, "a rule key as a String"))?;
                Ok((
                    key,
                    strings(ruby, pair.entry::<Value>(1)?, "a rule's sources")?,
                ))
            })
            .collect::<Result<Vec<_>, Error>>()?;
        let roles = role_names
            .into_iter()
            .map(|name| {
                role(
                    ruby,
                    &read_text(ruby, name.as_value(), || "role".to_string())?,
                )
            })
            .collect::<Result<Vec<_>, Error>>()?;
        let sources = entries
            .into_iter()
            .map(|(key, sources)| {
                Ok((
                    read_text(ruby, key.as_value(), || "rule key".to_string())?,
                    sources
                        .into_iter()
                        .map(|source| {
                            read_text(ruby, source.as_value(), || "rule source".to_string())
                        })
                        .collect::<Result<Vec<_>, Error>>()?,
                ))
            })
            .collect::<Result<Vec<_>, Error>>()?;
        let compiled = Decision::compile(roles, &sources, bars);
        drop(sources);
        let inner = compiled.map_err(|err| {
            lookup_error(ruby, &["Lain", "Ext", "Regions", "BadShape"], move || {
                err.to_string()
            })
        })?;
        let decider = ruby.obj_wrap(Decider {
            inner: Arc::new(inner),
        });
        decider.freeze();
        Ok(decider)
    }

    fn fields_of(ruby: &Ruby, fields: RArray) -> Result<Vec<(usize, usize)>, Error> {
        let bad = || {
            Error::new(
                ruby.exception_arg_error(),
                "fields must be [start, end] pairs of byte offsets",
            )
        };
        fields
            .into_iter()
            .map(|field| {
                let pair = RArray::from_value(field)
                    .filter(|pair| pair.len() == 2)
                    .ok_or_else(bad)?;
                let offset = |at: isize| {
                    pair.entry::<Value>(at)
                        .ok()
                        .and_then(Integer::from_value)
                        .and_then(|offset| offset.to_usize().ok())
                        .ok_or_else(bad)
                };
                Ok((offset(0)?, offset(1)?))
            })
            .collect()
    }

    impl Decider {
        /// `#decide(scan, fields)` -> frozen `[start, end, shape_index]` rows,
        /// 1 for each span a pattern names a secret by. `fields` are the
        /// checksum fields' `[start, end]` value spans.
        fn decide(
            ruby: &Ruby,
            rb_self: &Decider,
            scan: Obj<Scan>,
            fields: RArray,
        ) -> Result<RArray, Error> {
            rb_self
                .inner
                .aligned(&scan.set)
                .map_err(|err| Error::new(ruby.exception_arg_error(), err.to_string()))?;
            let release = HOLD_BELOW.releases(scan.text.len());
            let decided = without_gvl_when(ruby, release, || {
                let fields = fields_of(ruby, fields)?;
                let (decision, set) = (Arc::clone(&rb_self.inner), Arc::clone(&scan.set));
                let (found, text) = (Arc::clone(&scan.found), Arc::clone(&scan.text));
                Ok(move |cancel: &Cancel<'_>| {
                    decision.decide_until(&set, &found, &text, &fields, cancel)
                })
            })?;
            let out = ruby.ary_from_iter(decided.into_iter().map(|found| {
                let row = ruby.ary_from_iter([
                    int(ruby, found.start),
                    int(ruby, found.end),
                    int(ruby, found.shape),
                ]);
                row.freeze();
                row
            }));
            out.freeze();
            Ok(out)
        }

        /// `#high?(token)`, over the token's bytes whatever its encoding.
        fn high(ruby: &Ruby, rb_self: &Decider, token: Value) -> Result<bool, Error> {
            let bytes = read_bytes(ruby, token, "a token to judge")?;
            Ok(rb_self.inner.high(&bytes))
        }

        /// `#predictable?(token, hinted)`, over the token's bytes.
        fn predictable(
            ruby: &Ruby,
            rb_self: &Decider,
            token: Value,
            hinted: bool,
        ) -> Result<bool, Error> {
            let bytes = read_bytes(ruby, token, "a token to judge")?;
            Ok(rb_self.inner.predictable(&bytes, hinted))
        }

        /// `#hinted_each?(tokens)` -> 1 frozen answer per token, in order,
        /// each over the token's bytes. Every token is read before any is judged.
        fn hinted_each(ruby: &Ruby, rb_self: &Decider, tokens: Value) -> Result<RArray, Error> {
            let read = byte_list(ruby, tokens, "tokens", "a token to judge")?;
            let out =
                ruby.ary_from_iter(read.iter().map(|bytes| rb_self.inner.hinted_token(bytes)));
            out.freeze();
            Ok(out)
        }

        /// `#secret_shaped_each?(tokens, hinted, root_segments)` -> 1 frozen answer per
        /// token, in order, each over the token's bytes. `hinted` holds 1
        /// Boolean per token and `root_segments` the project root's segments, read once
        /// for the whole batch. Every String is read before any token is judged.
        fn secret_shaped_each(
            ruby: &Ruby,
            rb_self: &Decider,
            tokens: Value,
            hinted: Value,
            root_segments: Value,
        ) -> Result<RArray, Error> {
            let read = byte_list(ruby, tokens, "tokens", "a token to judge")?;
            let hinted = RArray::from_value(hinted)
                .ok_or_else(|| refused(ruby, "hinted as an Array"))?
                .to_vec::<bool>()?;
            if hinted.len() != read.len() {
                return Err(Error::new(
                    ruby.exception_arg_error(),
                    format!(
                        "hinted needs 1 per token: {} for {}",
                        hinted.len(),
                        read.len()
                    ),
                ));
            }
            let root_segments = byte_list(ruby, root_segments, "root segments", "a root segment")?;
            let root_segments: Vec<&[u8]> =
                root_segments.iter().map(|segment| &segment[..]).collect();
            let out =
                ruby.ary_from_iter(read.iter().zip(hinted).map(|(bytes, hinted)| {
                    rb_self.inner.secret_shaped(bytes, hinted, &root_segments)
                }));
            out.freeze();
            Ok(out)
        }
    }

    fn byte_list<'a>(
        ruby: &'a Ruby,
        list: Value,
        what: &str,
        each: &'a str,
    ) -> Result<Vec<impl std::ops::Deref<Target = [u8]> + use<'a>>, Error> {
        RArray::from_value(list)
            .ok_or_else(|| {
                Error::new(
                    ruby.exception_type_error(),
                    format!("{what} must be an Array of Strings"),
                )
            })?
            .into_iter()
            .map(|item| read_bytes(ruby, item, each))
            .collect()
    }

    /// Registers `Lain::Ext::Regions.decider` and `Decider`.
    pub fn define(ruby: &Ruby, regions: RModule) -> Result<(), Error> {
        regions.define_singleton_method("decider", function!(decider, 3))?;
        let decider = regions.define_class("Decider", ruby.class_object())?;
        decider.undef_default_alloc_func();
        decider.define_method("decide", method!(Decider::decide, 2))?;
        decider.define_method("high?", method!(Decider::high, 1))?;
        decider.define_method("hinted_each?", method!(Decider::hinted_each, 1))?;
        decider.define_method("predictable?", method!(Decider::predictable, 2))?;
        decider.define_method(
            "secret_shaped_each?",
            method!(Decider::secret_shaped_each, 3),
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::nogvl::Cancel;
    use crate::regions::{Scan, Set};

    const AWS: &str = "AKIA[0-9A-Z]{16}";

    fn rules() -> Vec<(String, Vec<String>)> {
        let one = |key: &str, source: &str| (key.to_string(), vec![source.to_string()]);
        vec![
            (
                "assignment".to_string(),
                vec![
                    r"(?ms)\A(?:[+-]{1,2}|[ \t]*)(?:export[ \t]+)?(?<key>[A-Za-z_][A-Za-z0-9_-]*)(?<separator>[ \t]*[:=][ \t]*)(?<value>\S.*)\z".to_string(),
                    r"(?ms)\A(?:(?:[^\s:\x00]+[:\x00]){1,2}(?:\d+:){0,2})?(?:[+-]{1,2}|[ \t]*)(?<key>[A-Za-z_][A-Za-z0-9_-]*)(?<separator>[ \t]*[:=][ \t]*)(?<value>\S.*)\z".to_string(),
                ],
            ),
            one("reference", r"(?m)\A(?-i:\$\{[A-Za-z_]\w*\}|\$[A-Z_][A-Z0-9_]*)\z"),
            one("name hint", r"(?mi)pass|(?-i:_PWD)|secret|token|api[_-]?key|session"),
            one("key suffix", r"(?m)\A[A-Z][A-Z0-9_]*[A-Z0-9]_KEY\z"),
            one("key value", r"(?m)\A(?=[^0-9]*[0-9])(?=[^A-Za-z]*[A-Za-z])[A-Za-z0-9+/=_.-]+\z"),
            one("secret naming", r"(?mi)pass(?!port)|secret|(?:\A|[_-]|(?<=[a-z0-9]))(?:token|key)\z"),
            one("ordinary value", r"(?mi)\A(?:\d+|/[\w.@+-]+(?:/[\w.@+-]+)*/?)\z"),
            one("substance", "(?m)[A-Za-z0-9]"),
            one("call value", r"(?m)\A[a-z]{1,16}(?:_[a-z]{1,16})+\((?:[a-z]+(?:,[ \t]*[a-z]+)*)?\)\z"),
            ("issuer".to_string(), vec![AWS.to_string(), r"(?<![\w-])sk-[A-Za-z0-9_-]{16,}".to_string()]),
            one("hex", r"(?m)\A[0-9a-fA-F]+\z"),
            one("base64", r"(?m)\A[A-Za-z0-9+/=_-]+\z"),
            one("word segment", r"(?m)\A(?:[a-z0-9._-]+|[A-Z0-9_]+|[A-Z][a-z]+)\z"),
            one("real word", "(?m)[A-Z][a-z]{2,}"),
            one("camel piece", r"(?m)\A(?:[A-Z][a-z]{2,}|[A-Z]{2,}|\d+[A-Z]?)+\z"),
            one(
                "identifier run",
                r"(?m)\A(?:(?=[A-Za-z0-9]*[A-Z][a-z]{2,})(?:[A-Z][a-z](?=[A-Z]))?(?:[A-Z][a-z]{2,}|[A-Z]{2,}(?=[A-Z][a-z]|[^A-Za-z]|\z)|\d+)+|(?:[a-z]+|[A-Z]+|\d+|(?=[a-z0-9]*[a-z])(?=[a-z0-9]*\d)[a-z0-9]{1,12}|(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*\d)[A-Z0-9]{1,12}|(?=[A-Za-z0-9]*[A-Z][a-z]{2,})(?:[A-Z][a-z](?=[A-Z]))?(?:[A-Z][a-z]{2,}|[A-Z]{2,}(?=[A-Z][a-z]|[^A-Za-z]|\z)|\d+)+)(?:_(?:[a-z]+|[A-Z]+|\d+|(?=[a-z0-9]*[a-z])(?=[a-z0-9]*\d)[a-z0-9]{1,12}|(?=[A-Z0-9]*[A-Z])(?=[A-Z0-9]*\d)[A-Z0-9]{1,12}|(?=[A-Za-z0-9]*[A-Z][a-z]{2,})(?:[A-Z][a-z](?=[A-Z]))?(?:[A-Z][a-z]{2,}|[A-Z]{2,}(?=[A-Z][a-z]|[^A-Za-z]|\z)|\d+)+)){2,})\z",
            ),
            one("word hex", r"(?m)\A[a-z][a-z0-9_]*(?:-[a-z][a-z0-9_]*)*-[0-9a-f]{8,16}\z"),
            one("tmpname", r"(?m)\A(?<prefix>.*?)(?:19|20)\d{6}-\d{1,10}-[0-9a-z]{1,7}\z"),
            one("digest hex", r"(?m)\A(?:[0-9a-f]{32}|[0-9a-f]{40}|[0-9a-f]{64}|[0-9a-f]{128})\z"),
            one("hinted hex", r"(?mi)\A(?=.*[a-f])[0-9a-f]{16,}\z"),
            (
                "hinted class".to_string(),
                vec!["(?m)[a-z]".to_string(), "(?m)[A-Z]".to_string(), "(?m)[0-9]".to_string()],
            ),
            (
                "content addressed".to_string(),
                vec![
                    r"(?m)\Anix\z".to_string(),
                    r"(?m)\Astore\z".to_string(),
                    r"(?m)\A[0-9a-df-np-sv-z]{32}-(?<name>.+)\z".to_string(),
                ],
            ),
            (
                "content addressed".to_string(),
                vec![
                    r"(?m)\Agit\z".to_string(),
                    r"(?m)\Aobjects\z".to_string(),
                    r"(?m)\A[0-9a-f]{2}\z".to_string(),
                    r"(?m)\A(?:[0-9a-f]{38}|[0-9a-f]{62})\z".to_string(),
                ],
            ),
            (
                "content addressed".to_string(),
                vec![
                    r"(?m)\A(?:models|datasets|spaces)--(?<name>[\w-]+)\z".to_string(),
                    r"(?m)\Asnapshots\z".to_string(),
                    r"(?m)\A[0-9a-f]{40}\z".to_string(),
                ],
            ),
            (
                "content addressed".to_string(),
                vec![r"(?m)\Asnapshots\z".to_string(), r"(?m)\A[0-9a-f]{40}\z".to_string()],
            ),
        ]
    }

    fn bars() -> Bars {
        Bars {
            hex_entropy: 3.0,
            hex_length: 20,
            base64_entropy: 4.2,
            base64_length: 24,
            substance_length: 6,
            identifier_words: 2,
            identifier_word_length: 3,
            identifier_digit_share: 60,
            hinted_length: 16,
            hinted_entropy: 3.5,
            hinted_hex_entropy: 3.0,
        }
    }

    /// The shapes `decide` reads, 1 per role.
    const SHAPES: [(&str, &str, Role); 6] = [
        ("aws", AWS, Role::Match),
        (
            "dotenv",
            r"(?m)^(?:[^\s:\x00]+:\d+:)?(?:export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*[ \t]*=[ \t]*\S+",
            Role::Match,
        ),
        (
            "yaml",
            r"(?m)^[A-Za-z_][A-Za-z0-9_-]*:[ \t]+\S+",
            Role::ShapedMatch,
        ),
        (
            "url",
            r"(?mi)\b[a-z][a-z0-9+.-]*://[^\s:/@?#]*:(?<value>[^\s@/?#]+)@",
            Role::CheckedValue,
        ),
        ("bearer", r"(?mi)\bBearer[ \t]+(?<value>\S+)", Role::Value),
        ("TOKEN", r"[A-Za-z0-9+/_-]{20,}={0,2}", Role::Unjudged),
    ];

    fn decider() -> Decider {
        let roles = SHAPES.iter().map(|&(_, _, role)| role).collect();
        Decider::compile(roles, &rules(), bars()).expect("rules compile")
    }

    fn set() -> Set {
        let shapes: Vec<(String, String, bool)> = SHAPES
            .iter()
            .map(|&(name, source, _)| (name.to_string(), source.to_string(), false))
            .collect();
        Set::compile(&shapes, &vec![Vec::new(); shapes.len()]).expect("shapes compile")
    }

    fn decided_with(text: &str, fields: &[(usize, usize)]) -> Vec<(usize, usize, &'static str)> {
        let set = set();
        let scan = set
            .scan_until(text.as_bytes(), &Cancel::never())
            .expect("never halted");
        let decider = decider();
        decider.aligned(&set).expect("aligned");
        decider
            .decide_until(&set, &scan, text.as_bytes(), fields, &Cancel::never())
            .expect("never halted")
            .into_iter()
            .map(|found| (found.start, found.end, SHAPES[found.shape].0))
            .collect()
    }

    fn decided(text: &str) -> Vec<(usize, usize, &'static str)> {
        decided_with(text, &[])
    }

    /// 30 distinct characters, about 4.9 bits each.
    const RANDOM: &str = "aB3dE5fG7hI9jK1lM2nO4pQ6rS8tU0";
    const DIGEST: &str = "da39a3ee5e6b4b0d3255bfef95601890afd80709";

    #[test]
    fn an_issuer_match_with_no_assignment_is_kept_whole() {
        assert_eq!(decided("x AKIAABCDEFGHABCDEFGH"), vec![(2, 22, "aws")]);
    }

    #[test]
    fn a_hinted_assignment_keeps_its_unquoted_value_once_per_reading() {
        assert_eq!(
            decided("DB_PASSWORD=\"hunter2pass\"\n"),
            vec![(13, 24, "dotenv"), (13, 24, "dotenv")]
        );
    }

    #[test]
    fn a_reading_of_a_grep_row_places_the_value_after_the_row_lead() {
        assert_eq!(
            decided("app.env:3:API_TOKEN=hunter2pass\n"),
            vec![(20, 31, "dotenv")]
        );
    }

    #[test]
    fn a_reference_is_never_a_value() {
        assert_eq!(decided("DB_PASSWORD=${SECRET_VALUE}\n"), vec![]);
        assert_eq!(decided("DB_PASSWORD='$SECRET_VALUE'\n"), vec![]);
    }

    #[test]
    fn an_ordinary_value_under_a_name_that_only_hints_is_dropped() {
        assert_eq!(decided("token_count=12345678\n"), vec![]);
        assert_eq!(decided("session_dir=/var/lib/app\n"), vec![]);
    }

    #[test]
    fn an_ordinary_value_under_a_name_that_names_a_secret_is_kept() {
        assert_eq!(
            decided("api_token=12345678\n"),
            vec![(10, 18, "dotenv"), (10, 18, "dotenv")]
        );
    }

    #[test]
    fn a_call_is_code_and_not_a_value() {
        assert_eq!(decided("session_key=read_config(path)\n"), vec![]);
    }

    #[test]
    fn a_short_or_unlettered_value_is_not_substantial() {
        assert_eq!(decided("password=abc12\n"), vec![]);
        assert_eq!(decided("password=\"%%%%%%%%\"\n"), vec![]);
        assert_eq!(
            decided("password=abc123\n"),
            vec![(9, 15, "dotenv"), (9, 15, "dotenv")]
        );
    }

    #[test]
    fn a_key_suffix_hints_only_glued_to_an_equals_over_letters_and_digits() {
        let kept = vec![(11, 20, "dotenv"), (11, 20, "dotenv")];
        assert_eq!(decided("DEPLOY_KEY=abc123def\n"), kept);
        assert_eq!(decided("DEPLOY_KEY = abc123def\n"), vec![]);
        assert_eq!(decided("DEPLOY_KEY=abcdefghij\n"), vec![]);
        assert_eq!(decided("Deploy_KEY=abc123def\n"), vec![]);
    }

    #[test]
    fn a_value_shaped_like_a_secret_is_kept_under_any_name() {
        let text = format!("note={RANDOM}\n");
        assert_eq!(decided(&text), vec![(5, 35, "dotenv"), (5, 35, "dotenv")]);
    }

    #[test]
    fn a_value_gated_shape_keeps_only_a_secret_shaped_value() {
        assert_eq!(decided("password: hunter2pass\n"), vec![]);
        let text = format!("note: {RANDOM}\n");
        assert_eq!(decided(&text), vec![(6, 36, "yaml"), (6, 36, "yaml")]);
    }

    #[test]
    fn a_checksum_field_covering_a_value_takes_its_shape_away() {
        let text = format!("note: {RANDOM}\n");
        assert_eq!(decided_with(&text, &[(6, 36)]), vec![]);
        assert_eq!(decided_with(&text, &[(0, 40)]), vec![]);
        assert_eq!(decided_with(&text, &[(7, 36)]).len(), 2);
        assert_eq!(decided_with(&text, &[(6, 35)]).len(), 2);
    }

    #[test]
    fn a_checksum_field_leaves_a_hinted_value_found() {
        let text = format!("password={RANDOM}\n");
        assert_eq!(decided_with(&text, &[(9, 39)]).len(), 2);
    }

    #[test]
    fn a_checked_value_must_be_real() {
        assert_eq!(
            decided("https://user:hunter2pass@host"),
            vec![(13, 24, "url")]
        );
        assert_eq!(decided("https://user:${PASS}@host"), vec![]);
        assert_eq!(decided("https://user:abc@host"), vec![]);
        assert_eq!(decided("https://user:%%%%%%%@host"), vec![]);
    }

    #[test]
    fn a_value_shape_keeps_its_value_unchecked() {
        assert_eq!(
            decided("Authorization: Bearer ${X}"),
            vec![(22, 26, "bearer")]
        );
    }

    #[test]
    fn a_shape_the_decision_does_not_judge_yields_nothing() {
        assert_eq!(decided(RANDOM), vec![]);
    }

    #[test]
    fn a_decider_refuses_a_scan_of_another_number_of_shapes() {
        let set = Set::compile(
            &[("aws".to_string(), AWS.to_string(), false)],
            &[Vec::new()],
        )
        .expect("compiles");
        assert!(decider().aligned(&set).is_err());
        assert!(decider().aligned(&self::set()).is_ok());
    }

    #[test]
    fn a_raised_cancel_halts_the_decision_before_its_next_match() {
        let set = set();
        let text = b"x AKIAABCDEFGHABCDEFGH";
        let scan = set
            .scan_until(text, &Cancel::never())
            .expect("never halted");
        let decider = decider();

        assert!(
            decider
                .decide_until(&set, &scan, text, &[], &Cancel::raised())
                .is_err()
        );
        assert!(
            decider
                .decide_until(&set, &Scan::default(), text, &[], &Cancel::raised())
                .is_ok()
        );
    }

    #[test]
    fn a_decision_that_cannot_finish_keeps_the_whole_match() {
        let mut rules = rules();
        let at = rules
            .iter()
            .position(|(key, _)| key == "key suffix")
            .expect("listed");
        rules[at].1 = vec![r"(?m)\A(a|aa)+\1c".to_string()];
        let roles = SHAPES.iter().map(|&(_, _, role)| role).collect();
        let decider = Decider::compile_with(roles, &rules, bars(), 50).expect("compiles");
        let set = set();
        let text = format!("{}=xyz\n", "a".repeat(40));
        let scan = set
            .scan_until(text.as_bytes(), &Cancel::never())
            .expect("never halted");

        let found = decider
            .decide_until(&set, &scan, text.as_bytes(), &[], &Cancel::never())
            .expect("never halted");

        assert_eq!(
            found
                .iter()
                .map(|c| (c.start, c.end, c.shape))
                .collect::<Vec<_>>(),
            vec![(0, 44, 1)]
        );
    }

    #[test]
    fn a_missing_rule_is_refused_by_its_key() {
        let rules: Vec<_> = rules()
            .into_iter()
            .filter(|(key, _)| key != "tmpname")
            .collect();
        let roles = SHAPES.iter().map(|&(_, _, role)| role).collect();
        let Err(refused) = Decider::compile(roles, &rules, bars()) else {
            panic!("a rule set without tmpname compiled");
        };
        assert!(refused.to_string().contains("tmpname"), "{refused}");
    }

    #[test]
    fn a_rule_that_does_not_compile_is_refused_by_its_key() {
        let mut rules = rules();
        rules[1].1 = vec!["(".to_string()];
        let roles = SHAPES.iter().map(|&(_, _, role)| role).collect();
        let Err(refused) = Decider::compile(roles, &rules, bars()) else {
            panic!("an unclosed group compiled");
        };
        assert!(refused.to_string().contains("reference"), "{refused}");
    }

    #[test]
    fn unquote_strips_whitespace_and_nul_then_1_quote_of_each_kind_at_each_end() {
        assert_eq!(unquote(b"\0 \t\"abc\"\n\x0b\x0c\r\0"), b"abc");
        assert_eq!(unquote(b"\"'abc'\""), b"abc");
        assert_eq!(unquote(b"'abc\""), b"abc");
        assert_eq!(unquote(b"\"\"abc\"\""), b"\"abc\"");
        assert_eq!(unquote(b"\""), b"");
        assert_eq!(unquote(b""), b"");
    }

    #[test]
    fn a_value_is_placed_at_the_first_occurrence_of_its_unquoted_text() {
        assert_eq!(first_at(b"\"abc\"", b"abc"), 1);
        assert_eq!(first_at(b"\"\"\"\"", b"\"\""), 0);
        assert_eq!(first_at(b"abc", b""), 0);
    }

    #[test]
    fn a_hex_token_needs_its_length_and_its_entropy() {
        let decider = decider();
        assert!(decider.high(b"0123456789abcdef0123"));
        assert!(!decider.high(b"0123456789abcdef012"));
        assert!(!decider.high(&[b'a'; 24]));
        assert!(!decider.high(b"0a0a0a0a0a0a0a0a0a0a0a0a"));
    }

    #[test]
    fn a_base64_token_needs_its_length_its_alphabet_and_its_entropy() {
        let decider = decider();
        assert!(decider.high(RANDOM.as_bytes()));
        assert!(decider.high(&RANDOM.as_bytes()[..24]));
        assert!(!decider.high(&RANDOM.as_bytes()[..23]));
        assert!(!decider.high(format!("{RANDOM}!").as_bytes()));
        assert!(!decider.high(b"abababababababababababababab"));
        assert!(!decider.high("aB3dE5fG7hI9jK1lM2nO4pQ6rS8tU\u{e9}".as_bytes()));
    }

    #[test]
    fn a_path_of_words_is_not_high_but_one_odd_segment_makes_it_so() {
        let decider = decider();
        assert!(!decider.high(b"abcdefgh/ijklmnop/qrstuvwx/yz012345"));
        assert!(decider.high(b"abcdefgh/ijklmnop/qrstuvwx/Yz01234X"));
    }

    #[test]
    fn a_digest_is_predictable_unless_a_name_hints() {
        let decider = decider();
        assert!(decider.predictable(DIGEST.as_bytes(), false));
        assert!(!decider.predictable(DIGEST.as_bytes(), true));
        assert!(!decider.predictable(&DIGEST.as_bytes()[..39], false));
    }

    #[test]
    fn an_alphabet_is_predictable() {
        assert!(decider().predictable(b"abcdefghijklmnopqrstuvwxyz", true));
    }

    #[test]
    fn a_single_segment_is_no_path() {
        assert!(!decider().predictable(b"/abcdefgh/", true));
    }

    #[test]
    fn a_path_is_predictable_when_every_segment_is_a_word_or_addressed() {
        let decider = decider();
        let paths: [&[u8]; 8] = [
            b"lib/word_count-46e9759e7fd1a230",
            b"models/SmolLM2-360M-Instruct-GGUF",
            b"tmp/d20241123-12345-abc1234",
            b"tmp/20241123-1-ab",
            b"tmp/Report20241123-1-ab",
            b"nix/store/0123456789abcdfghijklmnpqrsvwxyz-Hello-World",
            b"models--Qwen--Qwen2-7B/snapshots/da39a3ee5e6b4b0d3255bfef95601890afd80709",
            b"git/objects/da/39a3ee5e6b4b0d3255bfef95601890afd80709",
        ];
        for path in paths {
            assert!(
                decider.predictable(path, true),
                "{}",
                String::from_utf8_lossy(path)
            );
        }
    }

    #[test]
    fn a_path_with_a_segment_that_is_neither_is_not_predictable() {
        let decider = decider();
        let paths: [&[u8]; 8] = [
            b"models/Smolxx-ab",
            b"models/SmolLM2-x7",
            b"tmp/Yz9Q20241123-1-ab",
            b"da39a3ee5e6b4b0d3255bfef95601890afd80709/foo",
            b"da39a3ee5e6b4b0d3255bfef95601890afd80709/snapshots",
            b"objects/da/39a3ee5e6b4b0d3255bfef95601890afd80709",
            b"nix/store/0123456789abcdfghijklmnpqrsvwxyz-Yz9QxR",
            b"models--Qwen--Yz9Q/snapshots/da39a3ee5e6b4b0d3255bfef95601890afd80709",
        ];
        for path in paths {
            assert!(
                !decider.predictable(path, true),
                "{}",
                String::from_utf8_lossy(path)
            );
        }
    }

    #[test]
    fn an_identifier_run_is_predictable_without_a_slash() {
        let decider = decider();
        let names: [&[u8]; 4] = [
            b"kai_matmul_clamp_f32_qsi8d32p1x8_qsi4c32p4x8_1x4x32_neon_dotprod",
            b"ggml_ftype_GGML_FTYPE_MOSTLY_Q4_0",
            b"VkPhysicalDeviceShaderBfloat16FeaturesKHR",
            b"SQ4BIT_KERNEL_COMP_1x8x2_4X8X4",
        ];
        for name in names {
            assert!(
                decider.predictable(name, true),
                "{}",
                String::from_utf8_lossy(name)
            );
        }
    }

    #[test]
    fn a_run_with_a_random_piece_is_not_an_identifier() {
        let decider = decider();
        let tokens: [&[u8]; 8] = [
            b"a8f3k2m9_x1z7q4w2_p0o9i8u7_y6t5r4e3",
            b"a8f3k2m9_x1z7q4w2_p0o9i8u7",
            b"a8f3k2m9_x1z7q4w2_p0o9i8u7_ab_cd",
            b"kai_matmul_9x8c7v6_p3o2i1u4_a1s2d3f4_k5j6h7g8",
            b"YixTuInEiNLBF5AfyaGdwq8Kkd",
            b"Qm9vT2s3x9_ZpL1aBc7Yw2_RtUv5NhGd8E_kJ4mQ6xP",
            b"AiNMeWhSal36gt8Sf4y31W79aI4joMeUjxJditW",
            b"whisper_params_Qm9vT2s3x9ZpL1aBc7Yw2RtUv5NhGd8E",
        ];
        for token in tokens {
            assert!(
                !decider.predictable(token, true),
                "{}",
                String::from_utf8_lossy(token)
            );
        }
    }

    #[test]
    fn an_addressed_hash_counts_only_in_its_place_in_the_run() {
        let decider = decider();
        assert!(decider.predictable(b"snapshots/da39a3ee5e6b4b0d3255bfef95601890afd80709", true));
        assert!(decider.predictable(
            b"x/snapshots/da39a3ee5e6b4b0d3255bfef95601890afd80709/y",
            true
        ));
        assert!(!decider.predictable(b"store/0123456789abcdfghijklmnpqrsvwxyz-Hello-World", true));
    }

    #[test]
    fn split_on_a_separator_drops_empty_pieces_and_does_not_overlap() {
        assert_eq!(pieces(b"a---b--", b"--"), vec![&b"a"[..], &b"-b"[..]]);
        assert_eq!(pieces(b"/a//b/", b"/"), vec![&b"a"[..], &b"b"[..]]);
        assert_eq!(pieces(b"", b"/"), Vec::<&[u8]>::new());
    }

    #[test]
    fn a_secret_shape_is_an_issuer_or_an_unpredictable_high_entropy_token() {
        let decider = decider();
        assert!(decider.secret_shaped(b"\"AKIAABCDEFGHABCDEFGH\"", false, &[]));
        assert!(decider.secret_shaped(format!("'{RANDOM}'").as_bytes(), false, &[]));
        assert!(!decider.secret_shaped(DIGEST.as_bytes(), false, &[]));
        assert!(decider.secret_shaped(DIGEST.as_bytes(), true, &[]));
        assert!(!decider.secret_shaped(b"hunter2pass", false, &[]));
    }

    const ROOT: [&[u8]; 8] = [
        b"home",
        b"alice",
        b"tmp",
        b"lain",
        b"sfb-Q3",
        b"runs",
        b"sandbox-1",
        b"nyotes",
    ];

    #[test]
    fn a_path_through_the_project_root_is_no_secret_where_the_root_is_known() {
        let decider = decider();
        let path = b"/home/alice/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes/SPEC";
        let doubled = b"/tmp/lain/sfb-Q3/home/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes";
        assert!(decider.secret_shaped(path, false, &[]));
        assert!(!decider.secret_shaped(path, false, &ROOT));
        assert!(!decider.secret_shaped(doubled, false, &ROOT));
    }

    #[test]
    fn a_segment_the_project_root_does_not_own_is_still_judged() {
        let decider = decider();
        let beside = format!("/home/alice/sfb-Q3/{RANDOM}");
        assert!(decider.secret_shaped(beside.as_bytes(), false, &ROOT));
        assert!(decider.secret_shaped(
            b"/home/alice/tmp/lain/sfb-Q4/runs/sandbox-1/nyotes/SPEC",
            false,
            &ROOT
        ));
        assert!(decider.secret_shaped(
            b"/home/alice/tmp/lain/sfb-Q3x/runs/sandbox-1/nyotes/SPEC",
            false,
            &ROOT
        ));
        assert!(decider.secret_shaped(b"wJalrXUtnFEMI/sfb-Q3/bPxRfiCYEXAMPLEKEY", false, &ROOT));
    }

    #[test]
    fn a_root_of_one_segment_excuses_that_segment_alone() {
        let decider = decider();
        let root_segments: [&[u8]; 1] = [b"sfb-Q3"];
        let path = b"/home/alice/tmp/lain/sfb-Q3/runs/sandbox-1/nyotes/SPEC";
        let beside = format!("/home/alice/sfb-Q3/{RANDOM}");
        assert!(!decider.secret_shaped(path, false, &root_segments));
        assert!(decider.secret_shaped(beside.as_bytes(), false, &root_segments));
        assert!(decider.secret_shaped(
            b"/home/alice/tmp/lain/sfb-Q4/runs/sandbox-1/nyotes/SPEC",
            false,
            &root_segments
        ));
    }

    /// Answers `Sensitivity::Entropy.hinted?` gave in Ruby.
    #[test]
    fn a_hinted_token_mixes_the_classes_or_is_hex_with_a_letter() {
        let decider = decider();
        let answers: [(&[u8], bool); 12] = [
            (b"Qm9vT2s3x9ZpL1aB", true),
            (b"Qm9vT2s3x9ZpL1a", false),
            (b"qm9vt2s3x9zpl1ab", false),
            (b"BLD20261018X7Q9ZK", false),
            (b"12345678901234567", false),
            (b"3f5a9c2e1d7b4086", true),
            (b"3F5A9C2E1D7B4086", true),
            (b"3f5a9c2e1d7b408", false),
            (b"aaaa1111bbbb2222", false),
            (b"Qm9vQm9vT2s3T2s3", false),
            (b"Qm9vT2s3/x9ZpL1aB", false),
            (b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef0123", false),
        ];
        for (token, want) in answers {
            assert_eq!(
                decider.hinted_token(token),
                want,
                "{}",
                String::from_utf8_lossy(token)
            );
        }
    }

    #[test]
    fn a_digest_width_hex_run_is_hinted_since_the_name_is_the_evidence() {
        assert!(decider().hinted_token(DIGEST.as_bytes()));
    }

    #[test]
    fn a_hinted_bar_is_met_at_its_value() {
        let decider = decider();
        assert!(decider.hinted_token(b"0123456a0123456a"));
        assert!(decider.hinted_token(b"AAbb11CCdE2fG3hI"));
    }

    #[test]
    fn a_byte_above_ascii_is_never_hinted() {
        assert!(!decider().hinted_token(b"Qm9vT2s3x9ZpL1aB\xff"));
    }

    fn shared() -> &'static Decider {
        static DECIDER: std::sync::OnceLock<Decider> = std::sync::OnceLock::new();
        DECIDER.get_or_init(decider)
    }

    const TOKEN_BYTES: &str = "[A-Za-z0-9+_/=-]";

    proptest::proptest! {
        #[test]
        fn hinted_is_false_for_any_token_with_a_slash(
            head in proptest::string::string_regex(&format!("{TOKEN_BYTES}{{0,40}}")).expect("regex"),
            tail in proptest::string::string_regex(&format!("{TOKEN_BYTES}{{0,40}}")).expect("regex"),
        ) {
            let token = format!("{head}/{tail}");
            proptest::prop_assert!(!shared().hinted_token(token.as_bytes()));
        }

        #[test]
        fn hinted_is_false_for_any_token_shorter_than_its_length(
            token in proptest::collection::vec(proptest::prelude::any::<u8>(), 0..16)
        ) {
            proptest::prop_assert!(!shared().hinted_token(&token));
        }

        #[test]
        fn hinted_is_monotone_in_entropy_for_a_fixed_class_mix(
            mix in proptest::sample::select(vec![Mix::Hex, Mix::Classes, Mix::Lacking]),
            low in 0.0f64..8.0,
            raise in 0.0f64..8.0,
        ) {
            let decider = shared();
            proptest::prop_assert!(!decider.clears(mix, low) || decider.clears(mix, low + raise));
        }
    }
}
