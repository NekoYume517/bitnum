///|
/// BN-19-1: rejection wording quotes the caller's input, and the CLI's rejection
/// sentence must stay one line.
///
/// `printable_text` exists because a `String` can carry code units that are not
/// characters (a lone surrogate has no UTF-8 form, so the wasm backend traps at
/// `fprintln` and the native one drops the line). It repaired exactly that case.
/// Every *other* non-printing unit still went through verbatim, and two of them
/// are worse than a dropped character because the message still prints:
///
/// * `U+000D U+000A` — `bitnum bits decimal64` with an argument holding a CRLF
///   writes `bitnum: cannot parse '1` on one line and `2': junk after the number`
///   on the next. The caller's data becomes a second line of the tool's own
///   output, which is exactly where a scripted reader looks for the verdict.
/// * `U+0001`, `U+001B` — an ESC sequence in an argument repaints the terminal;
///   the message claims to quote the input and instead executes it.
///
/// The rule this test pins: **a rejection is one line, and every invisible unit in
/// the quoted input is spelled `\u{XXXX}`**. Printable non-ASCII is quoted
/// unchanged (an emoji really is a character — `EscapeInvalidUtf8` covers the
/// opposite direction); a lone surrogate is named by its code unit instead of
/// being folded into U+FFFD, so a reader can still see which unit was rejected.

///|
test "rejection wording keeps a multi-line argument on one line" {
  let cr = (0x000D).unsafe_to_char().to_string()
  let lf = (0x000A).unsafe_to_char().to_string()
  let crlf = "1" + cr + lf + "2"
  let shown = printable_text(crlf)
  inspect(shown.contains("\u{000D}"), content="false")
  inspect(shown.contains("\u{000A}"), content="false")
  inspect(shown, content="1\\u{000D}\\u{000A}2")
}

///|
test "rejection wording escapes the control and format categories" {
  // C0 controls other than CR/LF, the ESC that starts a terminal sequence,
  // DEL, the C1 range, a bidi override, a zero-width space, a BOM, and U+FFFD
  // itself (a caller's own replacement character is still not text the reader
  // wrote).
  let cases : Array[(Int32, String)] = [
    (0x0001, "\\u{0001}"),
    (0x0009, "\\u{0009}"),
    (0x001B, "\\u{001B}"),
    (0x007F, "\\u{007F}"),
    (0x0085, "\\u{0085}"),
    (0x202E, "\\u{202E}"),
    (0x200B, "\\u{200B}"),
    (0xFEFF, "\\u{FEFF}"),
    (0xFFFD, "\\u{FFFD}"),
  ]
  for pair in cases {
    let (unit, spelled) = pair
    inspect(printable_text(unit.unsafe_to_char().to_string()), content=spelled)
  }
}

///|
test "rejection wording keeps characters a human can read" {
  for
    text in ["1.23", "a b", "-7.50", "é", "🐛", "中文", "A2300000000003D0"] {
    inspect(printable_text(text), content=text)
  }
}

///|
test "rejection wording names a lone surrogate by its code unit" {
  // A lone surrogate can only be built with `Int::unsafe_to_char`; no literal
  // escape and no argv path can produce one.
  inspect(
    printable_text((0xD800).unsafe_to_char().to_string()),
    content="\\u{D800}",
  )
  inspect(
    printable_text((0xDFFF).unsafe_to_char().to_string()),
    content="\\u{DFFF}",
  )
}

///|
test "rejection wording does not split an astral character" {
  // An astral scalar occupies two code units; the walk must step over the low
  // half instead of reading it as a missing character and emitting U+FFFD.
  let text = "x🐛y"
  inspect(printable_text(text), content=text)
  inspect(printable_text(text).length(), content="4")
}

///|
/// BN-28: the escaped set was two thirds of the set the documents name.
///
/// `API.md` (§错误回显, §8) and `error.mbt` both promise that a character in
/// general category `Cf` is spelled `\u{…}`. The code was a hand-written list of
/// *some* `Cf` blocks, and two of the misses are the ones that matter: `U+2067`
/// and `U+2068` are `RLI` and `FSI`, the middle two of the four bidi isolates,
/// written as `code == 0x2066 || code == 0x2069` — a range spelled as if it were
/// its endpoints. A raw `RLI` in a quoted argument reorders the rest of the line,
/// which is the one thing this function exists to stop (`U+202E` was locked, its
/// three siblings were not). `U+E0001` was the other shape of the same miss: the
/// tag block starts at `U+E0001`, and the range started at `U+E0020`.
///
/// The judgement is the **set**, in both directions:
///
/// * every code point of every documented block must be escaped, so a block that
///   silently loses a member fails here rather than in a terminal;
/// * the code points one past each edge must *not* be escaped, so a range that
///   grew to cover legal text fails too — over-escaping mangles a name in a
///   report, which is how `U+E0100` below is justified.
test "rejection wording escapes the whole documented format set, and only it" {
  // Cf blocks of Unicode 15.1 (unchanged in 16.0), plus the BMP variation
  // selectors, which the same paragraph names and `is_non_printing` covers.
  let blocks : Array[(Int32, Int32)] = [
    (0x00AD, 0x00AD), // SOFT HYPHEN
    (0x0600, 0x0605), // ARABIC NUMBER SIGN … ARABIC NUMBER MARK ABOVE
    (0x061C, 0x061C), // ARABIC LETTER MARK
    (0x06DD, 0x06DD), // ARABIC END OF AYAH
    (0x070F, 0x070F), // SYRIAC ABBREVIATION MARK
    (0x0890, 0x0891), // ARABIC POUND MARK ABOVE, ARABIC PIASTRE MARK ABOVE
    (0x08E2, 0x08E2), // ARABIC DISPUTED END OF AYAH
    (0x180E, 0x180E), // MONGOLIAN VOWEL SEPARATOR
    (0x200B, 0x200F), // ZWSP, ZWNJ, ZWJ, LRM, RLM
    (0x202A, 0x202E), // LRE, RLE, PDF, LRO, RLO
    (0x2060, 0x2064), // WORD JOINER … INVISIBLE PLUS
    (0x2066, 0x2069), // LRI, RLI, FSI, PDI
    (0xFE00, 0xFE0F), // VARIATION SELECTOR-1 … -16
    (0xFEFF, 0xFEFF), // ZERO WIDTH NO-BREAK SPACE (BOM)
    (0xFFF9, 0xFFFB), // INTERLINEAR ANNOTATION ANCHOR … TERMINATOR
    (0x110BD, 0x110BD), // KAITHI NUMBER SIGN
    (0x110CD, 0x110CD), // KAITHI NUMBER SIGN ABOVE
    (0x13430, 0x1343F), // EGYPTIAN HIEROGLYPH FORMAT CONTROLS
    (0x1BCA0, 0x1BCA3), // SHORTHAND FORMAT LETTER OVERLAP … CONTINUING OVERLAP
    (0x1D173, 0x1D17A), // MUSICAL SYMBOL BEGIN BEAM … END TIE
    (0xE0001, 0xE0001), // LANGUAGE TAG
    (0xE0020, 0xE007F), // TAG SPACE … CANCEL TAG
  ]
  // `U+2029` is PARAGRAPH SEPARATOR: escaped for its own reason, so it is not a
  // witness for "the edge of a Cf block stayed printable".
  let escaped_for_another_reason : Array[Int32] = [0x2029]
  let missed : Array[Int32] = []
  let overreached : Array[Int32] = []
  for block in blocks {
    let (start, end) = block
    for code in start..<=end {
      if not(escapes_one(code)) {
        missed.push(code)
      }
    }
    for edge in [start - 1, end + 1] {
      let skip = escaped_for_another_reason.contains(edge)
      if not(skip) && escapes_one(edge) {
        overreached.push(edge)
      }
    }
  }
  // A cell that names the first offender, so a failure says which block moved.
  let first_missed = if missed.length() > 0 { missed[0] } else { -1 }
  let first_overreached = if overreached.length() > 0 {
    overreached[0]
  } else {
    -1
  }
  inspect(first_missed, content="-1")
  inspect(first_overreached, content="-1")
  inspect(missed.length(), content="0")
  inspect(overreached.length(), content="0")
  // The four isolates by name: the two that were missing are the reason this
  // test exists, and naming them keeps the failure readable when it fires.
  inspect(printable_text("\u{2066}"), content="\\u{2066}")
  inspect(printable_text("\u{2067}"), content="\\u{2067}")
  inspect(printable_text("\u{2068}"), content="\\u{2068}")
  inspect(printable_text("\u{2069}"), content="\\u{2069}")
  // A supplementary variation selector is **not** escaped, and that is a
  // decision, not an oversight: it attaches to a visible base character
  // (`葛` + `U+E0100` is the registered ideographic variation sequence for the
  // JIS form of that name), so escaping it would turn a legal CJK name into a
  // row of escapes while hiding nothing that can move the cursor.
  let ivs = "葛\u{E0100}"
  inspect(printable_text(ivs), content=ivs)
}

///|
/// Whether `printable_text` spells one code point as an escape instead of quoting
/// it. The predicate is the *shape* ("this unit was replaced"), not the escape's
/// text, so it cannot be satisfied by a merely wrong spelling — `BN-27` owns the
/// spelling, this owns membership.
fn escapes_one(code : Int32) -> Bool {
  let text = code.unsafe_to_char().to_string()
  printable_text(text) != text
}

///|
/// BN-27: the escape of a scalar **above** the BMP spelled only its low four
/// nibbles.
///
/// `write_hex4` was written for code units, which are always below `U+10000`, and
/// then reused for code *points*: `U+E0041` (LANGUAGE TAG LATIN A) came out as
/// `\u{0041}` — the letter `A`. That is not a truncated spell of the right
/// character, it is the name of a different one, so the report pointed a reader at
/// printable text while the byte they were looking for was an invisible format
/// character. The tag block is where this set lives above the BMP, i.e. the only
/// place in the set where the width matters, so both ends of it are checked.
///
/// The judgement is the spelled text, not its length: `\u{0020}` and `\u{E0020}`
/// are both 8 and 9 characters wide, and only one of them names a tag character.
test "rejection wording spells every digit of an astral code point" {
  inspect(
    printable_text((0xE0020).unsafe_to_char().to_string()),
    content="\\u{E0020}",
  )
  inspect(
    printable_text((0xE007F).unsafe_to_char().to_string()),
    content="\\u{E007F}",
  )
  // The four-digit spelling of `U+E007F` is `U+007F` — DEL, a printable-looking
  // name for a character that is not there. The escape must not produce it.
  inspect(
    printable_text((0xE007F).unsafe_to_char().to_string()).contains("\\u{007F}"),
    content="false",
  )
}
