///|
/// The package's single error type.
///
/// Every variant carries the *numbers needed to reproduce the rejection*: which
/// code, which value, which range. A bare "invalid input" would leave the caller
/// unable to tell a malformed container from a value the container honestly
/// cannot hold, and this package refuses to conflate the two (PLAN.md §1.2).

///|
#derive(Debug)
pub(all) suberror BitnumError {
  /// A DPD code that no 3-digit triple maps to. `code` is the 10-bit value,
  /// `resolved` describes the 8/9 sequence the decoder produced for it.
  DpdRedundantCodeAccepted(UInt32, String)
  /// A combination-field value that is not Infinity/NaN and not a digit prefix.
  CombinationInvalid(UInt32)
  /// `digits` decimal digits wanted, `capacity` available in this format.
  CoefficientTooLarge(Int32, Int32)
  /// `value`, `min`, `max` of the biased exponent slot for this format.
  ///
  /// `Int64` for the same reason as `UnbiasedExponentOutOfRange`: the biased value
  /// is `exponent + bias`, and an exponent that is a legal `Int32` can still make
  /// that sum leave `Int32` — `1e2147483647` wants a biased `2147483748`. Reporting
  /// the wrapped `-2147483548` instead describes a number the caller never wrote
  /// (BN-B3).
  ExponentOutOfRange(Int64, Int64, Int64)
  /// `value`, `min`, `max` of a **true** (unbiased) exponent that the format
  /// cannot carry. Separate from `ExponentOutOfRange` on purpose: the two checks
  /// ask different questions — one bounds the biased field, the other bounds the
  /// mathematical exponent — and sharing one wording made the message
  /// self-contradictory (`biased exponent 96 out of range [-101, 90]`, where 96 is
  /// a true exponent and the bounds are true exponents).
  ///
  /// The fields are `Int64` because the value this reports can legitimately exceed
  /// `Int32`: `parse_decimal` sums a fractional-digit count with an explicit
  /// exponent, and `0.01e-2147483647` wants `-2147483649`. Narrowing the report
  /// back to `Int32` would wrap it into a different, plausible number — exactly
  /// the defect this variant exists to report (BN-B3).
  ///
  /// When the magnitude is too wide even for `Int64` (`1e9999999999999999999`),
  /// the reported value **saturates** to `Int64::MIN` / `Int64::MAX` with the
  /// input's own sign, and the bounds are always the container's
  /// `[-2147483648, 2147483647]`. Saturating is honest about degree ("far past
  /// the container") and never mints a number by wrapping; the alternative —
  /// reporting the scanned prefix — was a weaker assertion that also ruled out
  /// negative lower bounds (2026-11-12 audit, C1).
  UnbiasedExponentOutOfRange(Int64, Int64, Int64)
  /// Source and target of a conversion that cannot be represented exactly — a
  /// *semantic* rejection: the input was understood, and the container is too small.
  InexactConversion(String)
  /// Text that no parser in this package can read at all: a decimal literal the
  /// grammar refuses, or a hex string with a non-hex character.
  ///
  /// Kept apart from `InexactConversion` because the two say different things and a
  /// shared prefix made both wrong (BN-B9). `nan` is not a number that got rounded;
  /// it is text the parser refused, and "cannot represent no digits in nan exactly"
  /// describes neither. The fields are the offending text and *why* it was refused,
  /// so `describe()` owns the whole sentence and no fragment has to be a
  /// grammatical part of one.
  UnparsableInput(String, String)
  /// `needed` units required, `got` units supplied.
  ///
  /// The unit is the **entry point's own count**, not one fixed unit: the two
  /// raisers count different things — `decode_bytes` counts bytes,
  /// `from_hex` counts hex digits (its `needed` is `hex_width()`, its `got`
  /// is `text.length()`). One variant serves both, so the sentence stays
  /// unit-neutral (`needed N, got M`) and each raiser's doc comment owns the
  /// unit; a sentence that named either unit would lie to the other caller —
  /// `from_hex`'s old `need 16 bytes, got 15` described decimal64's 8-byte
  /// container in bytes it never counted (2026-11-23 audit). The CLI
  /// translates the pair at its boundary (`decimal64 is 16 hex digits, got
  /// 15`), and `wire_width_message_test.mbt` builds the byte-count sentence
  /// from the fields for the caller the unit really fits. A bit pattern
  /// wider than its format is a different quantity with its own variant,
  /// `WirePatternTooWide`.
  TruncatedInput(Int32, Int32)
  /// A wire pattern wider than the format: `width` bits supplied, `capacity` bits
  /// the format holds.
  ///
  /// Split out of `TruncatedInput` for the reason BN-B5 split the two exponent
  /// variants: one wording covering two quantities said `need 32 bytes, got 33`
  /// about a **decimal32**, which is four bytes wide. `decode_raw` takes a bit
  /// string, so its report speaks bits (2026-11-17 audit, BN-p).
  WirePatternTooWide(Int32, Int32)
  /// Payload width `width` requested, container holds `capacity`.
  NanPayloadTooLarge(Int32, Int32)
  /// A decimal digit buffer whose length is not a multiple of three, which no
  /// DPD continuation field can hold.
  DpdDigitGroupMisaligned(Int32)
  /// A DPD code outside the ten-bit domain `0..1023`.
  ///
  /// The decode side reads `bits >> 9 .. bits >> 0`, so a wider argument used to be
  /// masked instead of refused: `dpd_decode3(1024)` answered `(0, 0, 0)`, a statement
  /// about 1024's low bits rather than about a DPD code. `code` is the argument as
  /// given, so the report names the number the caller wrote (2026-11-17 audit).
  DpdCodeOutOfRange(Int32)
}

///|
/// `text` rendered as something a human — or a script parsing stdout — can read
/// on one line.
///
/// A message is text for a human, and the runtime encodes it when it is printed.
/// A `String` can hold code units that are not characters (a lone surrogate has
/// no UTF-8 form), and it can hold characters that *are* characters but do not
/// print: `U+000D`/`U+000A` end the line, `U+001B` starts a terminal sequence that
/// repaints the screen. Both families have to leave the message safe:
///
/// * A code unit that is not a character becomes `\u{XXXX}` naming that unit. It
///   used to become U+FFFD, which said only "something was here" — the error
///   field keeps the caller's text verbatim, so a reader that wants to locate the
///   offending unit had nothing to locate.
/// * A character in general category `Cc`, `Cf`, `Zl` or `Zp`, plus `U+FFFD`
///   itself, also becomes `\u{…}`, with as many hex digits as the code point has
///   (four below `U+10000`, more above it — a four-digit spell of `U+E0041` would
///   name `U+0041`, which is the letter `A`). Everything else is quoted
///   unchanged: printable non-ASCII is a character, and calling an emoji (or a
///   CJK extension ideograph) broken would be a lie.
///
/// `U+0020` is deliberately kept: it cannot move the cursor, and a CSV- or
/// shell-flavoured message that printed `\u{0020}` would be harder to read than
/// the input it describes. This is the same repair `from_hex` (2026-11-23) and
/// `parse_decimal` (2026-11-24) got on the *acceptance* side; this is the
/// *reporting* side, and it is the third and last place a rejection sentence
/// could smuggle caller data into the tool's own line-oriented output.
pub fn printable_text(text : String) -> String {
  let sb = StringBuilder()
  let n = text.length()
  let mut i = 0
  while i < n {
    match text.get_char(i) {
      Some(c) => {
        let code = c.to_int()
        if is_non_printing(code) {
          sb.write_string("\\u{")
          write_escape(sb, code)
          sb.write_string("}")
        } else {
          sb.write_char(c)
        }
        // A scalar above the BMP occupies two code units; the walk must step
        // over the low half, which decodes to nothing on its own.
        i = i + (if code > 0xFFFF { 2 } else { 1 })
      }
      None => {
        sb.write_string("\\u{")
        write_hex4_raw(sb, text.code_unit_at(i).to_int())
        sb.write_string("}")
        i = i + 1
      }
    }
  }
  sb.to_string()
}

///|
/// Whether a scalar has to be spelled as an escape rather than quoted.
///
/// `Cc` (C0/C1 controls, `U+007F`), `Cf` (bidi overrides, zero-width joiners,
/// the BOM), the two line/paragraph separators, and `U+FFFD` — which is what
/// this module used to write for "no character", so a caller's real U+FFFD would
/// otherwise be indistinguishable from that report.
fn is_non_printing(code : Int32) -> Bool {
  if code < 0x20 || (code >= 0x7F && code <= 0x9F) {
    true // Cc
  } else if code == 0x2028 || code == 0x2029 {
    true // Zl, Zp
  } else if code == 0xFFFD {
    true // the placeholder this module no longer writes
  } else {
    is_format_char(code)
  }
}

///|
/// `Cf` — Unicode 15.1, unchanged in 16.0 — plus the BMP variation selectors,
/// both of which the two paragraphs above name.
///
/// Every block is written as its two edges. That is the whole lesson of BN-28:
/// the isolate block was spelled `code == 0x2066 || code == 0x2069`, i.e. as its
/// endpoints instead of as the range between them, so `RLI` and `FSI` — the two
/// members that reorder text — went out verbatim while the documents promised
/// `Cf`. `printable_text_test.mbt` now walks every code point between each pair
/// of edges, and one past each end.
///
/// The supplementary variation selectors (`U+E0100..U+E01EF`) are deliberately
/// **not** here: they attach to a visible base character and belong to the text
/// (`葛` + `U+E0100` is a registered ideographic variation sequence), so spelling
/// them would mangle a legal name without hiding anything that can move the
/// cursor.
fn is_format_char(code : Int32) -> Bool {
  // Every block below is written as its two **edges**, and the edges are the
  // ones the UCD `Cf` listing gives — not a pair of representative members. That
  // is the whole lesson of BN-28 and BN-32: BN-28 spelled the isolate block as
  // `0x2066 || 0x2069` (two endpoints, so `RLI`/`FSI` between them leaked), and
  // BN-32 then closed the run at `0x2069` and skipped the *next* block,
  // `U+206A..U+206F` (the deprecated shaping controls), because a block list
  // that stops where the code stops cannot notice a block at all. The `Cf` set
  // is now mirrored one block per line, and `printable_text_cf_table_test.mbt`
  // walks every point of it, so a block can only go missing here if it is
  // missing from the data too.
  //
  // The bidi controls and joiners first: the ones that can reorder a line of output.
  (code >= 0x200B && code <= 0x200F) || // ZWSP, ZWNJ, ZWJ, LRM, RLM
  (code >= 0x202A && code <= 0x202E) || // LRE, RLE, PDF, LRO, RLO
  (code >= 0x2060 && code <= 0x2064) || // WORD JOINER … INVISIBLE PLUS
  (code >= 0x2066 && code <= 0x2069) || // LRI, RLI, FSI, PDI
  (code >= 0x206A && code <= 0x206F) || // INHIBIT SYMMETRIC SWAPPING … NOMINAL DIGIT SHAPES (BN-32)
  code == 0x061C || // ARABIC LETTER MARK
  // The rest of `Cf`: invisible units, spelled rather than quoted because a
  // reader of a rejection has no other way to see that one was there.
  code == 0x00AD || // SOFT HYPHEN
  (code >= 0x0600 && code <= 0x0605) || // ARABIC NUMBER SIGN … ARABIC NUMBER MARK ABOVE
  code == 0x06DD || // ARABIC END OF AYAH
  code == 0x070F || // SYRIAC ABBREVIATION MARK
  (code >= 0x0890 && code <= 0x0891) || // ARABIC POUND MARK ABOVE, ARABIC PIASTRE MARK ABOVE
  code == 0x08E2 || // ARABIC DISPUTED END OF AYAH
  code == 0x180E || // MONGOLIAN VOWEL SEPARATOR
  code == 0xFEFF || // ZERO WIDTH NO-BREAK SPACE (BOM)
  (code >= 0xFFF9 && code <= 0xFFFB) || // INTERLINEAR ANNOTATION ANCHOR … TERMINATOR
  code == 0x110BD || // KAITHI NUMBER SIGN
  code == 0x110CD || // KAITHI NUMBER SIGN ABOVE
  (code >= 0x13430 && code <= 0x1343F) || // EGYPTIAN HIEROGLYPH FORMAT CONTROLS
  (code >= 0x1BCA0 && code <= 0x1BCA3) || // SHORTHAND FORMAT LETTER OVERLAP … CONTINUING OVERLAP
  (code >= 0x1D173 && code <= 0x1D17A) || // MUSICAL SYMBOL BEGIN BEAM … END TIE
  code == 0xE0001 || // LANGUAGE TAG
  (code >= 0xE0020 && code <= 0xE007F) || // TAG SPACE … CANCEL TAG
  // BMP variation selectors, named by the paragraphs above alongside `Cf`.
  (code >= 0xFE00 && code <= 0xFE0F) // VARIATION SELECTOR-1 … -16
}

///|
/// `\u{XXXX…}` with every hex digit the code point actually has: four below
/// `U+10000`, five up to `U+FFFFF`, six above that.
///
/// The width is derived from the value rather than declared by the caller.
/// `write_hex4` used to take it as a precondition — "for a code point below
/// `U+10000`" — and its one caller in `printable_text` broke it for every format
/// character above the BMP, so `U+E0041` was spelled `\u{0041}`: not a short
/// spell of the right character but the name of a **different**, printable one
/// (BN-27).
fn write_escape(sb : StringBuilder, code : Int32) -> Unit {
  if code > 0xFFFFF {
    write_hex_padded(sb, code, 6)
  } else if code > 0xFFFF {
    write_hex_padded(sb, code, 5)
  } else {
    write_hex_padded(sb, code, 4)
  }
}

///|
/// Same, for a raw code unit (which may be a surrogate and therefore always
/// below `U+10000`).
fn write_hex4_raw(sb : StringBuilder, unit : Int32) -> Unit {
  write_hex_padded(sb, unit, 4)
}

///|
fn write_hex_padded(sb : StringBuilder, value : Int32, digits : Int32) -> Unit {
  let mut shift = (digits - 1) * 4
  while shift >= 0 {
    let nibble = (value >> shift) & 0xF
    sb.write_char(
      (if nibble < 10 {
        '0'.to_int() + nibble
      } else {
        'A'.to_int() + nibble - 10
      }).unsafe_to_char(),
    )
    shift = shift - 4
  }
}

///|
/// Human-readable description, used by the CLI and by tests that want to assert
/// on the *content* of a rejection rather than merely that it happened.
pub fn BitnumError::describe(self : BitnumError) -> String {
  match self {
    DpdRedundantCodeAccepted(code, resolved) =>
      "DPD code 0x\{code.to_string(radix=16)} is redundant (no canonical 3-digit input): decodes to \{resolved}"
    CombinationInvalid(comb) =>
      "invalid combination field 0x\{comb.to_string(radix=16)}"
    CoefficientTooLarge(digits, capacity) =>
      "coefficient has \{digits} decimal digits, this format holds \{capacity}"
    ExponentOutOfRange(value, min, max) =>
      "biased exponent \{value} out of range [\{min}, \{max}]"
    UnbiasedExponentOutOfRange(value, min, max) =>
      "exponent \{value} out of range [\{min}, \{max}]"
    InexactConversion(what) => "cannot represent \{what} exactly"
    UnparsableInput(text, why) =>
      "cannot parse '\{printable_text(text)}': \{why}"
    TruncatedInput(needed, got) => "needed \{needed}, got \{got}"
    WirePatternTooWide(width, capacity) =>
      "wire pattern needs \{width} bits, this format holds \{capacity}"
    NanPayloadTooLarge(width, capacity) =>
      "NaN payload needs \{width} bits, container holds \{capacity}"
    DpdDigitGroupMisaligned(len) =>
      "digit buffer length \{len} is not a multiple of 3"
    DpdCodeOutOfRange(code) => "DPD code \{code} is not a 10-bit code (0..1023)"
  }
}
