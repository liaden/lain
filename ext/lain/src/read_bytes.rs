#![cfg(not(test))]
//! **The second way data enters this crate, for bytes read as bytes.** `read_text`
//! refuses any String whose bytes are not its UTF-8 text, because an offset into
//! a transcoded copy would be wrong. A byte scan has no such copy: it reads the
//! bytes exactly as they sit, in whatever encoding, and its offsets are byte
//! offsets into the caller's String. `Lain::Ext::Regions::Set#scan` reads a
//! file's bytes as they came off disk. `Lain::Ext::Regions::Decider#high?`,
//! `#predictable?`, `#secret_shaped_each?` and `#hinted_each?` (each token of a
//! batch) read a token's bytes too: a non-ASCII
//! byte fails every length, entropy and path judgement they make, in any
//! encoding, so a length or an entropy is reached only for an ASCII token,
//! where a byte is a character, and the alphabet run was always counted over
//! bytes. The issuer patterns behind `#secret_shaped_each?` can match
//! bytes above 0x7F, and its one caller passes tokens that are ASCII by shape.
//! `Lain::Ext::Entropy` reads a token's bytes for its own measures, and
//! `Lain::Ext::Toml` reads a file's bytes to parse it.
//!
//! `spec/lain/rust/regions_spec.rb` holds this policy's examples.

use magnus::{Error, RString, Ruby, Value};
use std::ops::Deref;

/// The bytes of the String `value`, copied, whatever its encoding. A Symbol is
/// refused: its text is not a file's bytes, and reading it would run Ruby.
///
/// # Errors
///
/// A `TypeError` naming `what`. It names no class, because asking Ruby for one
/// runs Ruby while the caller may hold Rust state.
pub(crate) fn read_bytes(
    ruby: &Ruby,
    value: Value,
    what: &str,
) -> Result<impl Deref<Target = [u8]> + Send + Sync + 'static, Error> {
    RString::from_value(value)
        .map(RString::to_bytes)
        .ok_or_else(|| {
            Error::new(
                ruby.exception_type_error(),
                format!("{what} must be a String of the bytes to scan"),
            )
        })
}
