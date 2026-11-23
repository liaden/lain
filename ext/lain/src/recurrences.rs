//! Where known secret spellings recur in a text.

use aho_corasick::{AhoCorasick, AhoCorasickKind, BuildError, MatchKind};

/// Past this many bytes of text times needles, 1 automaton pass costs less than
/// a search per needle: building it takes a fixed ~20us however short the
/// text, which a 48-byte text over 3 secrets never earns back.
const AUTOMATON_FROM: usize = 64 * 1024;

/// Each `(start, end)` at which a needle occurs in `text`, ordered by needle
/// and then by start. A needle's own occurrences never overlap, as a search
/// that resumes after each match finds them; occurrences of different needles
/// may. An empty needle occurs nowhere.
///
/// # Errors
///
/// The automaton could not be built over `needles`.
pub fn find(text: &[u8], needles: &[Vec<u8>]) -> Result<Vec<(usize, usize)>, BuildError> {
    if text.len().saturating_mul(needles.len()) >= AUTOMATON_FROM {
        automaton(text, needles)
    } else {
        Ok(scan(text, needles))
    }
}

/// One search per needle.
fn scan(text: &[u8], needles: &[Vec<u8>]) -> Vec<(usize, usize)> {
    let mut found = Vec::new();
    for (head, needle) in needles.iter().filter_map(|n| Some((*n.first()?, n))) {
        let mut from = 0;
        while let Some(at) = text[from..].iter().position(|&byte| byte == head) {
            let start = from + at;
            if text[start..].starts_with(needle) {
                found.push((start, start + needle.len()));
                from = start + needle.len();
            } else {
                from = start + 1;
            }
        }
    }
    found
}

/// One pass over the text for every needle.
fn automaton(text: &[u8], needles: &[Vec<u8>]) -> Result<Vec<(usize, usize)>, BuildError> {
    let finder = AhoCorasick::builder()
        .match_kind(MatchKind::Standard)
        .kind(Some(AhoCorasickKind::ContiguousNFA))
        .build(needles)?;
    let mut resume = vec![0; needles.len()];
    let mut found = Vec::new();
    for hit in finder.find_overlapping_iter(text) {
        let needle = hit.pattern().as_usize();
        if hit.end() > hit.start() && hit.start() >= resume[needle] {
            resume[needle] = hit.end();
            found.push((needle, hit.start(), hit.end()));
        }
    }
    found.sort_unstable();
    Ok(found
        .into_iter()
        .map(|(_, start, end)| (start, end))
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    fn needles(of: &[&str]) -> Vec<Vec<u8>> {
        of.iter().map(|text| text.as_bytes().to_vec()).collect()
    }

    fn model(text: &[u8], needles: &[Vec<u8>]) -> Vec<(usize, usize)> {
        let mut found = Vec::new();
        for needle in needles {
            let mut from = 0;
            while from + needle.len() <= text.len() {
                if &text[from..from + needle.len()] == needle.as_slice() {
                    found.push((from, from + needle.len()));
                    from += needle.len();
                } else {
                    from += 1;
                }
            }
        }
        found
    }

    #[test]
    fn overlapping_secrets_are_both_found() {
        let found = find(
            b"abcdef123456789",
            &needles(&["abcdef123456", "def123456789"]),
        )
        .unwrap();
        assert_eq!(found, vec![(0, 12), (3, 15)]);
    }

    #[test]
    fn a_needle_resumes_after_its_own_match() {
        assert_eq!(
            find(b"aaaaa", &needles(&["aa"])).unwrap(),
            vec![(0, 2), (2, 4)]
        );
    }

    #[test]
    fn occurrences_are_ordered_by_needle_then_start() {
        let found = find(b"bb aa bb aa", &needles(&["aa", "bb"])).unwrap();
        assert_eq!(found, vec![(3, 5), (9, 11), (0, 2), (6, 8)]);
    }

    #[test]
    fn an_empty_needle_occurs_nowhere() {
        let set = vec![Vec::new(), b"ab".to_vec()];
        assert_eq!(scan(b"abab", &set), vec![(0, 2), (2, 4)]);
        assert_eq!(automaton(b"abab", &set).unwrap(), vec![(0, 2), (2, 4)]);
    }

    #[test]
    fn a_text_past_the_threshold_is_found_by_the_automaton_as_a_search_would() {
        let text = b"xxabcdef123456789yy".repeat(AUTOMATON_FROM / 19 + 1);
        let set = needles(&["abcdef123456", "def123456789"]);
        assert!(text.len() * set.len() >= AUTOMATON_FROM);
        assert_eq!(find(&text, &set).unwrap(), scan(&text, &set));
    }

    #[test]
    fn no_needles_find_nothing() {
        assert!(find(b"anything", &[]).unwrap().is_empty());
    }

    #[test]
    fn bytes_that_are_not_text_are_found() {
        let found = find(&[0xFF, 0xFE, 0x00, 0x41, 0x00], &[vec![0xFE, 0x00, 0x41]]).unwrap();
        assert_eq!(found, vec![(1, 4)]);
    }

    proptest! {
        #[test]
        fn every_span_holds_the_bytes_of_a_needle(
            text in proptest::collection::vec(0u8..4, 0..64),
            set in proptest::collection::vec(proptest::collection::vec(0u8..4, 1..6), 0..5),
        ) {
            for found in [scan(&text, &set), automaton(&text, &set).unwrap()] {
                for (start, end) in found {
                    prop_assert!(set.iter().any(|needle| needle.as_slice() == &text[start..end]));
                }
            }
        }

        #[test]
        fn both_ways_find_the_spans_of_a_search_per_needle(
            text in proptest::collection::vec(0u8..4, 0..64),
            set in proptest::collection::vec(proptest::collection::vec(0u8..4, 1..6), 0..5),
        ) {
            let mut unique = set.clone();
            unique.sort();
            unique.dedup();
            let expected = model(&text, &unique);
            prop_assert_eq!(scan(&text, &unique), expected.clone());
            prop_assert_eq!(automaton(&text, &unique).unwrap(), expected);
        }
    }
}

/// The magnus surface: `Lain::Ext::Recurrences`.
#[cfg(not(test))]
pub mod ffi {
    use super::find;
    use crate::ffi::int;
    use crate::read_bytes::read_bytes;
    use magnus::{Error, ExceptionClass, RArray, RModule, Ruby, Value, function, prelude::*};

    /// `Lain::Ext::Recurrences.find(text, needles)` -> `[[start, finish], ...]`
    /// byte offsets, ordered by needle and then start.
    fn find_in(ruby: &Ruby, text: Value, needles: RArray) -> Result<RArray, Error> {
        let text = read_bytes(ruby, text, "text to search")?;
        let needles = needles
            .into_iter()
            .map(|needle| read_bytes(ruby, needle, "a needle").map(|bytes| bytes.to_vec()))
            .collect::<Result<Vec<_>, Error>>()?;
        let spans = find(&text, &needles)
            .map_err(|err| Error::new(ruby.exception_runtime_error(), err.to_string()))?;
        let out = ruby.ary_new_capa(spans.len());
        for (start, finish) in spans {
            out.push(ruby.ary_from_iter([int(ruby, start), int(ruby, finish)]))?;
        }
        Ok(out)
    }

    /// Register `Lain::Ext::Recurrences`. Called from `lib.rs`'s `init`.
    pub fn define(_ruby: &Ruby, ext: RModule, _lain_error: ExceptionClass) -> Result<(), Error> {
        let recurrences = ext.define_module("Recurrences")?;
        recurrences.define_singleton_method("find", function!(find_in, 2))?;
        Ok(())
    }
}
