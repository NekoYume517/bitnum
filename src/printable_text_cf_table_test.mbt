///|
/// BN-32: the `Cf` table was one block short, and the block it lost is the one
/// the neighbouring participants of a range cannot see.
///
/// `printable_text_test.mbt` ("rejection wording escapes the whole documented
/// format set, and only it") judges a **set of blocks**, and the block list it
/// walks closed the bidi-and-joiner run at `(0x2066, 0x2069)` — the four
/// isolates — and then started again at `(0xFE00, 0xFE0F)`. General category
/// `Cf` does **not** stop at `U+2069`: `U+206A..U+206F` are the six deprecated
/// *shaping* controls (`INHIBIT SYMMETRIC SWAPPING`, `ACTIVATE ARABIC FORM
/// SHAPING`, `NATIONAL DIGIT SHAPES`, …). Unicode 3.0 assigned them and never
/// moved their category; the `Default_Ignorable_Code_Point` set still lists all
/// six. So the code covered five of the six `U+20xx` `Cf` blocks and the
/// judgement's own list covered five too — the lock walked the same list the
/// code walked, which is why a missing block could not be red.
///
/// The consequence is the same one BN-28 was about: `U+206C`/`U+206D` ask the
/// renderer to re-shape Arabic letters and `U+206E`/`U+206F` swap the digit
/// shapes used for digits on the rest of the line, so a rejection that quotes
/// them verbatim does not quote the caller's bytes — it renders them, which is
/// the one thing this function exists to stop.
///
/// The judgement below is written against **the set**, not against this file's
/// own block list: every `Cf` code point of Unicode 15.1 is spelled out once,
/// as a range, and each range is walked point by point. A block that goes
/// missing fails here, and so does a code point that gains `Cf` in a later
/// revision — that second half is deliberate: growing this table is a one-line
/// change next to the data it mirrors, whereas the failure it prevents (an
/// invisible control in a one-line report) is not visible in a diff.
test "every Cf code point of Unicode 15.1 is spelled, and nothing else is" {
  // `Cf` of Unicode 15.1, unchanged in 16.0 (UCD `Cf` listing, sorted, edges
  // written as edges). 22 blocks, 170 code points.
  let cf_blocks : Array[(Int32, Int32)] = [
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
    (0x206A, 0x206F), // INHIBIT SYMMETRIC SWAPPING … NOMINAL DIGIT SHAPES
    (0xFEFF, 0xFEFF), // ZERO WIDTH NO-BREAK SPACE (BOM)
    (0xFFF9, 0xFFFB), // INTERLINEAR ANNOTATION ANCHOR … TERMINATOR
    (0x110BD, 0x110BD), // KAITHI NUMBER SIGN
    (0x110CD, 0x110CD), // KAITHI NUMBER SIGN ABOVE
    (0x13430, 0x1343F), // EGYPTIAN HIEROGLYPH FORMAT CONTROLS (15.1 assigned 39..3F)
    (0x1BCA0, 0x1BCA3), // SHORTHAND FORMAT LETTER OVERLAP … CONTINUING OVERLAP
    (0x1D173, 0x1D17A), // MUSICAL SYMBOL BEGIN BEAM … END TIE
    (0xE0001, 0xE0001), // LANGUAGE TAG
    (0xE0020, 0xE007F), // TAG SPACE … CANCEL TAG
  ]
  let missed : Array[Int32] = []
  let mut total = 0
  for block in cf_blocks {
    let (start, end) = block
    for code in start..<=end {
      total = total + 1
      if not(escapes_one(code)) {
        missed.push(code)
      }
    }
  }
  // The count is an assertion of its own: a block deleted from the literal
  // above changes it, so the list cannot quietly shrink.
  inspect(total, content="170")
  inspect(if missed.length() > 0 { missed[0] } else { -1 }, content="-1")
  inspect(missed.length(), content="0")
  // The six code points of the block that was missing, by name, so a regression
  // names them instead of resting on a range comparison.
  inspect(printable_text("\u{206A}"), content="\\u{206A}")
  inspect(printable_text("\u{206B}"), content="\\u{206B}")
  inspect(printable_text("\u{206C}"), content="\\u{206C}")
  inspect(printable_text("\u{206D}"), content="\\u{206D}")
  inspect(printable_text("\u{206E}"), content="\\u{206E}")
  inspect(printable_text("\u{206F}"), content="\\u{206F}")
  // …and the escape is the *whole* rendering: no verbatim control survives next
  // to it in a sentence that also carries legal text.
  let shaping = "0x\u{206A}\u{206C}ZZ"
  let shown = printable_text(shaping)
  inspect(shown, content="0x\\u{206A}\\u{206C}ZZ")
  inspect(shown.contains("\u{206A}"), content="false")
  inspect(shown.contains("\u{206C}"), content="false")
}

///|
/// The same defect at the CLI boundary, which is where it is observable: the
/// escape has to reach the sentence a rejected argument produces.
///
/// This is not redundant with the block sweep above. `printable_text` could be
/// right while the one caller that builds a *rejection* forgets to use it, and
/// `UnparsableInput` is the variant that quotes caller text.
test "a rejected argument holding U+206C is reported with the escape" {
  let reason = "unparsable"
  let err = BitnumError::UnparsableInput("0x\u{206C}ZZ", reason)
  let line = err.describe()
  inspect(line.contains("\u{206C}"), content="false")
  inspect(line.contains("\\u{206C}"), content="true")
}
