///|
/// BN-17-1 / BN-17-2 as a **class**: `printable_text` is total on *every* string a
/// `String` can hold, and the strings it cannot decode are exactly the lone
/// surrogates.
///
/// The defect was an echo that was not total: a `String` may hold a code unit that
/// is not a character (a lone surrogate), and the printing layer has to encode it as
/// UTF-8 — which has no form for one. Native silently dropped the line; wasm trapped
/// at `moonbit.fprintln`, so the CLI's contract could not even be asserted there.
///
/// `error_echo_test.mbt` pins four endpoints and `parse_decimal_surrogate_test.mbt`
/// sweeps the parse slots. Neither proves the *function*: "four endpoints" is a
/// sample of a 2048-member family, and the interesting question is not whether the
/// endpoints are handled but whether any code unit at all can escape.
///
/// So this file sweeps the whole family:
///
///   - every one of the 2,048 lone surrogates (0xD800..0xDFFF), alone and embedded
///   - every one of them at every position of a small host string
///   - the whole BMP below the surrogates, to show the escape set is *only* what it
///     claims: a decodable scalar is echoed verbatim unless it is non-printing
///
/// The oracle is the definition, not a second implementation: `printable_text` must
/// return a string that (a) contains no lone surrogate, and (b) round-trips through
/// `get_char` at every position — i.e. it is genuinely printable text.

///|
/// A one-code-unit string holding `unit`, built by `Char::from_int` so no surrogate
/// pair can be formed on the way in.
fn lone_unit(unit : Int32) -> String {
  let sb = StringBuilder::new(capacity=1)
  sb.write_char(unit.unsafe_to_char())
  sb.to_string()
}

///|
/// Whether `s` can be printed: every position decodes to a character. This is the
/// property the defect violated, stated directly.
fn is_printable_string(s : String) -> Bool {
  let mut i = 0
  let n = s.length()
  while i < n {
    match s.get_char(i) {
      Some(c) => i = i + (if c.to_int() > 0xFFFF { 2 } else { 1 })
      None => return false
    }
  }
  true
}

///|
test "BN-17 class: all 2048 lone surrogates escape, alone and embedded" {
  let mut bad = 0
  let mut checked = 0
  let log : Array[String] = []
  for unit in 0xD800..<0xE000 {
    let raw = lone_unit(unit)
    // Alone.
    checked = checked + 1
    let alone = printable_text(raw)
    if not(is_printable_string(alone)) || alone == raw {
      bad = bad + 1
      if log.length() < 8 {
        log.push("alone unit=\{unit} -> '\{alone}'")
      }
    }
    // Embedded between two ASCII letters, at the front, and at the back. The
    // position matters: the walk advances by two on a scalar above the BMP, so an
    // off-by-one in that step would drop or double a *neighbouring* code unit and
    // only show up when one is present.
    for host in ["a" + raw + "b", raw + "ab", "ab" + raw, "a" + raw, raw + "b"] {
      checked = checked + 1
      let out = printable_text(host)
      if not(is_printable_string(out)) {
        bad = bad + 1
        if log.length() < 8 {
          log.push("embedded unit=\{unit} not printable: '\{out}'")
        }
      }
      // The escape must not swallow or duplicate the ASCII neighbours.
      if not(out.contains("a")) && host.contains("a") {
        bad = bad + 1
        if log.length() < 8 {
          log.push("embedded unit=\{unit} lost an 'a': '\{out}'")
        }
      }
      if not(out.contains("b")) && host.contains("b") {
        bad = bad + 1
        if log.length() < 8 {
          log.push("embedded unit=\{unit} lost a 'b': '\{out}'")
        }
      }
    }
  }
  // 2048 units x 6 shapes.
  inspect(checked, content="12288")
  for line in log {
    println(line)
  }
  inspect(bad, content="0")
}

///|
test "BN-17 class: a run of lone surrogates escapes every unit" {
  // All **leading** surrogates (0xD800..0xDBFF), so no two neighbours can form a
  // valid pair. The first draft of this test used the whole 0xD800..0xDFFF block
  // and asserted 2048 escapes; it measured 2046, and the measurement was right —
  // the run passes through 0xDBFF then 0xDC00, and *that* adjacent pair is a legal
  // surrogate pair which `get_char` decodes to one scalar. So the run is not 2048
  // lone units, it is 2046 lone units and one character. Restricting to the leading
  // half is what makes the family actually lone.
  let sb = StringBuilder::new(capacity=1024)
  for unit in 0xD800..<0xDC00 {
    sb.write_char(unit.unsafe_to_char())
  }
  let raw = sb.to_string()
  let out = printable_text(raw)
  inspect(is_printable_string(out), content="true")
  // Every unit produced its own `\u{...}` escape, so the escapes count matches.
  let mut escapes = 0
  for i in 0..<out.length() {
    if out.code_unit_at(i) == '\\' {
      escapes = escapes + 1
    }
  }
  inspect(escapes, content="1024")
}

///|
test "BN-17 class: a valid surrogate pair is decoded, not escaped" {
  // The complement of the test above, and the reason it had to be narrowed: two
  // adjacent units that *do* form a scalar must come back as that scalar. A
  // `printable_text` that escaped every code unit in the surrogate block would pass
  // a "no lone surrogate survives" test while mangling every astral character — so
  // the family is split here, and both halves are asserted.
  let pair = lone_unit(0xD83D) + lone_unit(0xDE00)
  let out = printable_text(pair)
  inspect(is_printable_string(out), content="true")
  // U+1F600 is a printing scalar, so it is echoed verbatim: two code units, no
  // escape. This is also what proves the walk's `i + 2` step is right — a `+ 1`
  // would re-enter the low half and escape it.
  inspect(out == pair, content="true")
  inspect(out.length(), content="2")
}

///|
test "BN-17 class: decodable scalars are echoed verbatim unless non-printing" {
  // The escape set is a claim, not a blanket. Sweep the BMP below the surrogate
  // block and check the rule in both directions: a printing scalar comes back
  // unchanged, a non-printing one comes back escaped — and never the other way
  // round. Without this, "everything is escaped" would pass the tests above.
  let mut bad = 0
  let mut escaped = 0
  let mut verbatim = 0
  for unit in 0..<0xD800 {
    let raw = lone_unit(unit)
    let out = printable_text(raw)
    if is_non_printing(unit) {
      escaped = escaped + 1
      if not(out.has_prefix("\\u{")) {
        bad = bad + 1
      }
    } else {
      verbatim = verbatim + 1
      if out != raw {
        bad = bad + 1
      }
    }
  }
  inspect(bad, content="0")
  // Both branches were actually exercised — a rule with one live side proves half.
  inspect(escaped > 0, content="true")
  inspect(verbatim > 0, content="true")
}

///|
test "BN-17 class: an escape of a non-printing scalar names its own code point" {
  // The escape has to carry the code point it stands for, in four or more hex
  // digits: BN-27 was this exact field losing its high digits for astral scalars,
  // so the assertion is on the *digits*, not on the prefix.
  let mut bad = 0
  for unit in 0..<0xD800 {
    if not(is_non_printing(unit)) {
      continue
    }
    let out = printable_text(lone_unit(unit))
    let want = unit.to_string(radix=16).to_upper()
    if not(out.contains(want)) {
      bad = bad + 1
    }
  }
  inspect(bad, content="0")
}
