// bitnum — CLI per PLAN.md §7.
//
//   bitnum value <format> <hexbytes>   bytes -> field breakdown + value
//   bitnum bits  <format> <value>      human expression -> hex bytes
//   bitnum table <format>              boundary value table
//   bitnum check <format> <hexbytes>   round-trip check
//
// Exit codes: 0 success / 1 data error / 2 usage error.
//
// Argument parsing is hand-written, like the sibling copybook project: four
// subcommands with positional arguments do not need a parser, and a generic one
// would obscure the fact that `bits` takes an expression while `value` takes hex.

///|
const EXIT_OK : Int32 = 0

///|
const EXIT_DATA : Int32 = 1

///|
const EXIT_USAGE : Int32 = 2

///|
fn usage_text() -> String {
  let sb = StringBuilder()
  sb.write_string(
    "bitnum — exact bit-level codecs for numeric interchange formats\n\n",
  )
  sb.write_string("Usage:\n")
  sb.write_string(
    "  bitnum value <format> <hexbytes>    bytes -> field breakdown + value\n",
  )
  sb.write_string(
    "  bitnum bits  <format> <value>       human expression -> hex bytes\n",
  )
  sb.write_string(
    "  bitnum table <format>               boundary value table\n",
  )
  sb.write_string("  bitnum check <format> <hexbytes>    round-trip check\n\n")
  sb.write_string(
    "formats: binary16, bfloat16, decimal32, decimal64, decimal128\n\n",
  )
  sb.write_string("Examples:\n")
  sb.write_string("  bitnum value binary16 0001\n")
  sb.write_string("  bitnum value decimal64 A2300000000003D0\n")
  sb.write_string("  bitnum bits  decimal64 -7.50\n")
  sb.write_string("  bitnum table decimal32\n")
  sb.to_string()
}

///|
/// How many leading strings of `@env.args()` belong to the runtime rather than to
/// this program.
///
/// `@env.args()` is the whole process command line. On the **js backend** the
/// interpreter is part of it: `node` is `argv[0]` and the compiled program path is
/// `argv[1]`, so `bitnum bits bfloat16 3.14` arrived as five strings, `args[1]` was
/// the program path, and every subcommand answered "bad command or wrong argument
/// count". MEASURED on `moonc v1.0.0-rc1`: the same `help x` is 3 strings on
/// wasm-gc and 4 on js. It is the same on 0.1.20261117 — a js-build property, not a
/// 1.0 regression, which is why it is fixed here rather than worked around.
///
/// Two `#cfg`-annotated items, because `#cfg` attaches to a declaration and a
/// statement-level `#cfg` does not parse.
#cfg(not(target="js"))
let argv_prefix : Int32 = 1

///|
#cfg(target="js")
let argv_prefix : Int32 = 2

///|
/// `argv` in the shape `dispatch` expects: index 0 is the program, index 1 the
/// subcommand. On wasm and wasm-gc that is what `@env.args()` already gives; on js
/// the interpreter is dropped and the program path keeps index 0.
fn program_argv() -> Array[String] {
  let all = @env.args()
  let out : Array[String] = Array::new(capacity=all.length())
  for i = argv_prefix - 1; i < all.length(); i = i + 1 {
    out.push(all[i])
  }
  out
}

///|
fn main raise {
  let args = program_argv()
  // wasm-gc has no separate stderr (`eprintln` falls back to stdout), so advisory
  // notes would be appended to the one authoritative hex line.
  note_enabled.val = should_emit_note(backend_has_stderr())
  if args.length() < 2 {
    eprintln(usage_text())
    @sys.exit(EXIT_USAGE)
  }
  let code = dispatch(args)
  @sys.exit(code)
}

///|
fn dispatch(args : Array[String]) -> Int32 raise {
  let cmd = args[1]
  if cmd == "-h" || cmd == "--help" || cmd == "help" {
    // `help` is a subcommand like the other four, so it answers to the same
    // argument-count rule: a stray word after it is a usage error (exit 2), not a
    // request for the usage text. Printing help and exiting 0 on `bitnum help x`
    // made this the one branch that silently accepted a malformed command line.
    if args.length() != 2 {
      eprintln("bitnum: '\{@lib.printable_text(cmd)}' takes no arguments\n")
      eprintln(usage_text())
      return EXIT_USAGE
    }
    println(usage_text())
    return EXIT_OK
  }
  if cmd == "value" && args.length() == 4 {
    return cmd_value(args[2], args[3])
  }
  if cmd == "bits" && args.length() == 4 {
    return cmd_bits(args[2], args[3])
  }
  if cmd == "table" && args.length() == 3 {
    return cmd_table(args[2])
  }
  if cmd == "check" && args.length() == 4 {
    return cmd_check(args[2], args[3])
  }
  eprintln("bitnum: bad command or wrong argument count\n")
  eprintln(usage_text())
  EXIT_USAGE
}

///|
/// The five formats the CLI accepts.
enum FormatName {
  Binary16Fmt
  Bfloat16Fmt
  DecimalFmt(@lib.DecimalFormat)
}

///|
/// Parse the format name, or report and return None.
fn check_format(name : String) -> FormatName? {
  match name {
    "binary16" => Some(Binary16Fmt)
    "bfloat16" => Some(Bfloat16Fmt)
    "decimal32" => Some(DecimalFmt(@lib.Decimal32))
    "decimal64" => Some(DecimalFmt(@lib.Decimal64))
    "decimal128" => Some(DecimalFmt(@lib.Decimal128))
    _ => {
      eprintln(
        "bitnum: unknown format '\{@lib.printable_text(name)}' (expected binary16, bfloat16, decimal32, decimal64, decimal128)",
      )
      None
    }
  }
}

///|
/// Parse a hex byte string into bytes, rejecting an odd length and a non-hex
/// character.
fn parse_hex_bytes(text : String) -> Bytes? {
  if text.length() % 2 != 0 {
    eprintln(
      "bitnum: hex input must have an even number of digits, got \{text.length()}",
    )
    return None
  }
  let n = text.length() / 2
  let out = Array::make(n, b'\x00')
  let upper = text.to_upper()
  for i in 0..<n {
    let hi = hex_digit(upper, i * 2)
    let lo = hex_digit(upper, i * 2 + 1)
    match (hi, lo) {
      (Some(h), Some(l)) => out[i] = ((h << 4) | l).to_byte()
      _ => {
        eprintln("bitnum: non-hex character in '\{@lib.printable_text(text)}'")
        return None
      }
    }
  }
  Some(Bytes::from_array(out))
}

///|
/// The value of the hex digit at code-unit offset `i`, or `None`.
///
/// Total on purpose (2026-11-17 audit, BN-n). `String::length()` counts UTF-16
/// code units, while `get_char(i)` addresses Unicode *scalars* by that same
/// offset — so for an astral-plane character (anything above U+FFFF: an emoji, a
/// mathematical alphanumeric, a CJK extension ideograph) `get_char` answers
/// `None` at the low-surrogate half. The unpadded `unwrap()` here therefore
/// aborted the process, and the even-length pre-check in `parse_hex_bytes`
/// cannot prevent it: `"🐛".length() == 2` passes, which is how
/// `bitnum value binary16 🐛` died with exit `-1073740791` instead of reporting
/// the non-hex character. `Some` here means "a hex digit", never "a character
/// exists", so folding the missing-character case into `None` is the same
/// rejection the caller already handles.
fn hex_digit(text : String, i : Int32) -> Int32? {
  match text.get_char(i) {
    None => None
    Some(c) =>
      if c >= '0' && c <= '9' {
        Some(c.to_int() - '0'.to_int())
      } else if c >= 'A' && c <= 'F' {
        Some(c.to_int() - 'A'.to_int() + 10)
      } else {
        None
      }
  }
}

///|
/// Two bytes, most significant first, to a UInt16.
fn bytes_to_u16(b : Bytes) -> UInt16 {
  ((b[0].to_int() << 8) | b[1].to_int()).to_uint16()
}

///|
/// `bitnum value <format> <hexbytes>`
fn cmd_value(format_name : String, hex : String) -> Int32 raise {
  let fmt = match check_format(format_name) {
    Some(f) => f
    None => return EXIT_USAGE
  }
  match fmt {
    Binary16Fmt =>
      match expect_two_bytes(hex, "binary16") {
        Some(bits) => {
          println(@lib.describe_binary16(bits))
          EXIT_OK
        }
        None => EXIT_DATA
      }
    Bfloat16Fmt =>
      match expect_two_bytes(hex, "bfloat16") {
        Some(bits) => {
          println(@lib.describe_bfloat16(bits))
          EXIT_OK
        }
        None => EXIT_DATA
      }
    DecimalFmt(f) => {
      let raw = match parse_decimal_hex(f, hex) {
        Some(r) => r
        None => return EXIT_DATA
      }
      let text = @lib.describe_decimal(f, raw) catch {
        e => {
          eprintln("bitnum: \{e.describe()}")
          return EXIT_DATA
        }
      }
      println(text)
      EXIT_OK
    }
  }
}

///|
/// Parse a decimal wire pattern, wording any length error in hex digits.
///
/// The library's `TruncatedInput` counts *bytes* (`decode_bytes` needs them), but
/// this is the hex spelling of the same input, so a message saying "need 16
/// bytes, got 15" for a 16-*character* string would name the wrong unit and
/// invite the reader to look for a byte problem that is not there. Translating at
/// the CLI boundary keeps the library's error honest for its own callers and the
/// CLI's message honest for its users.
fn parse_decimal_hex(f : @lib.DecimalFormat, hex : String) -> BigInt? {
  Some(f.from_hex(hex)) catch {
    TruncatedInput(needed, got) => {
      eprintln("bitnum: \{f.name()} is \{needed} hex digits, got \{got}")
      None
    }
    e => {
      eprintln("bitnum: \{e.describe()}")
      None
    }
  }
}

///|
/// Decode two bytes of hex, reporting a length mismatch in the format's own terms.
fn expect_two_bytes(hex : String, format_name : String) -> UInt16? {
  match parse_hex_bytes(hex) {
    Some(b) =>
      if b.length() != 2 {
        eprintln("bitnum: \{format_name} is 2 bytes, got \{b.length()}")
        None
      } else {
        Some(bytes_to_u16(b))
      }
    None => None
  }
}

///|
/// `bitnum bits <format> <value>`
///
/// For the binary formats the input is a decimal number converted in the format's
/// own rounding (nearest, ties to even) — the only sensible reading of "human
/// expression" for a float. A rounded result is reported on stderr so a piped
/// stdout stays clean.
fn cmd_bits(format_name : String, text : String) -> Int32 raise {
  let fmt = match check_format(format_name) {
    Some(f) => f
    None => return EXIT_USAGE
  }
  match fmt {
    Binary16Fmt => report_bits_outcome(binary16_bits(text))
    Bfloat16Fmt => report_bits_outcome(bfloat16_bits(text))
    DecimalFmt(f) => {
      let value = @lib.parse_decimal(text) catch {
        e => {
          eprintln("bitnum: \{e.describe()}")
          return EXIT_DATA
        }
      }
      let bytes = f.encode_bytes(value) catch {
        e => {
          eprintln("bitnum: \{e.describe()}")
          return EXIT_DATA
        }
      }
      println(hex_of_bytes(bytes))
      EXIT_OK
    }
  }
}

///|
/// What reading a `bits` literal produced.
///
/// Three outcomes, because they are three different things and folding them into
/// one `Double` is exactly how BN-1 hid a rejected literal inside a valid `+0`:
/// `LiteralOk` carries a value that will encode faithfully, `LiteralOverflow`
/// carries the infinite value that IEEE 754 §7.4 asks round-to-nearest to
/// produce, and `LiteralSyntaxError` carries nothing because there is nothing to
/// convert.
enum BitsLiteral {
  LiteralOk(Double)
  LiteralOverflow(Double)
  LiteralSyntaxError
}

///|
/// The result of `bits` for a binary format: either the hex to print plus the
/// note to send to stderr, or the rejection wording. Keeping stdout and stderr
/// separate here is what lets the note stay on stderr so a piped stdout is clean.
enum BitsOutcome {
  BitsHex(String, String)
  BitsRejected(String)
}

///|
/// Read a `bits` literal into one of the three outcomes.
///
/// `strconv.parse_double` raises for both a syntax error and a value outside
/// binary64, so the two `Failure` messages are what tells them apart. That
/// distinction is the whole point of BN-1: "1.2.3" is not a number and must be
/// reported, while "1e999" is a number whose IEEE value is infinity and must be
/// converted. Treating both as `+0` violated PLAN.md §1.2 (never silently
/// correct a non-canonical input) in the first case and §1.3 (do not guess) in
/// the second.
fn read_double_literal(text : String) -> BitsLiteral {
  match text {
    "nan" | "NaN" =>
      // The IEEE spelling is accepted because probing the specials is the point
      // of `bits`; it is a value, not a syntax error.
      LiteralOk(@lib.quiet_nan_double())
    "inf" | "Infinity" | "+Infinity" => LiteralOk(@lib.infinity_double())
    "-inf" | "-Infinity" => LiteralOk(-@lib.infinity_double())
    _ =>
      LiteralOk(@strconv.parse_double(text[:])) catch {
        Failure(msg) =>
          // Core reports the two conditions with these two fixed messages.
          if msg == "value out of range" {
            LiteralOverflow(overflow_double_of_literal(text))
          } else {
            LiteralSyntaxError
          }
        _ => LiteralSyntaxError
      }
  }
}

///|
/// The value round-to-nearest gives an out-of-range decimal literal: an infinity
/// with the literal's own sign. The sign is read from the text (a leading `-`)
/// rather than from a parsed value, because there is no parsed value to read.
fn overflow_double_of_literal(text : String) -> Double {
  let negative = text.length() > 0 && text.get_char(0).unwrap() == '-'
  if negative {
    -@lib.infinity_double()
  } else {
    @lib.infinity_double()
  }
}

///|
/// The note for a conversion. Never empty for an overflow: `7C00` alone would
/// look like a faithful encoding of the number the user typed, so the wording
/// says the input was too large and names it.
fn bits_note(
  conv : @lib.FloatConversion,
  overflow : Bool,
  text : String,
) -> String {
  if overflow {
    "'\{@lib.printable_text(text)}' is too large for binary64; rounded to infinity (inexact)"
  } else if conv.inexact {
    "rounded (inexact)"
  } else {
    ""
  }
}

///|
/// The note for a literal that is *nonzero* but whose binary64 value is zero.
///
/// This is the mirror of the overflow note and it exists for the same reason: `0000`
/// alone cannot be distinguished from a faithful encoding of `0`, and the codec's
/// `inexact` flag is silent here because the value it received really was an exact
/// zero — the rounding happened one step earlier, in the parse (BN-B10).
///
/// Worded in the same family as the overflow note so a caller matching on
/// "too large/small for binary64" sees one pattern.
fn binary64_underflow_note(text : String) -> String {
  "'\{@lib.printable_text(text)}' is too small for binary64; rounded to zero (inexact)"
}

///|
/// Whether the literal denotes a nonzero value that binary64 collapsed to zero.
///
/// The test is on the *text*, not on a parsed value, because by the time there is a
/// value it is already zero and "was this zero in the source?" is unanswerable. A
/// literal is judged nonzero when it has at least one nonzero digit anywhere before
/// the exponent marker — that covers `1e-999`, `0.0001e-999` and `1.2e-400`, and
/// excludes `0`, `0.0`, `-0`, `+0`, `0e-999` and `000.000e-5`, which all denote zero
/// and whose conversion to zero is exact.
fn literal_has_nonzero_digit(text : String) -> Bool {
  for i in 0..<text.length() {
    let c = text.get_char(i).unwrap()
    if c == 'e' || c == 'E' {
      // The exponent's digits say how far to shift, not how big the value is, so the
      // scan stops here.
      break
    }
    if c >= '1' && c <= '9' {
      return true
    }
  }
  false
}

///|
/// The note a literal deserves when the parse produced zero: the underflow note for a
/// nonzero literal, nothing at all for an actual zero.
fn underflow_note(text : String) -> String {
  if literal_has_nonzero_digit(text) {
    binary64_underflow_note(text)
  } else {
    ""
  }
}

///|
/// Convert a literal to binary16 wire bytes.
fn binary16_bits(text : String) -> BitsOutcome {
  match read_double_literal(text) {
    LiteralSyntaxError =>
      BitsRejected("bitnum: not a number: '\{@lib.printable_text(text)}'")
    // The literal travels with the value on both non-overflow paths: the underflow
    // note needs the text to tell a nonzero literal that parsed to zero from a
    // literal that *is* zero (BN-B10).
    LiteralOk(x) => binary16_convert(x, false, text)
    LiteralOverflow(x) => binary16_convert(x, true, text)
  }
}

///|
fn binary16_convert(x : Double, overflow : Bool, text : String) -> BitsOutcome {
  try {
    let conv = @lib.of_f64(x, @lib.NearestEven)
    // `x == 0.0` is true for both signed zeros, which is what is wanted here: the
    // choice between "the literal underflowed" and "the literal was zero" is made
    // from the text, not from the sign of a value that is already zero.
    let note = if not(overflow) && x == 0.0 {
      underflow_note(text)
    } else {
      bits_note(conv, overflow, text)
    }
    BitsHex(hex_of_bytes(word_to_bytes(conv.bits.to_uint(), 2)), note)
  } catch {
    e => BitsRejected("bitnum: \{e.describe()}")
  }
}

///|
/// Convert a literal to bfloat16 wire bytes.
///
/// Unlike binary16, this conversion has **two** narrowing steps and the first one
/// happens before the codec is reached: bfloat16 is the high half of a binary32, so
/// the value must first survive `Double -> Float`. That step is invisible to
/// `of_f32`'s `inexact` flag — an f32 infinity converts to a bfloat16 infinity
/// *exactly* — so the overflow has to be diagnosed on the value the user wrote,
/// which is what `binary32_overflow` does (BN-B4).
fn bfloat16_bits(text : String) -> BitsOutcome {
  match read_double_literal(text) {
    LiteralSyntaxError =>
      BitsRejected("bitnum: not a number: '\{@lib.printable_text(text)}'")
    // `text` is passed through even on the non-overflow path because the binary32
    // note names the literal, and which of the two overflows fired is not known
    // until the value is inspected. `bits_note` ignores it when nothing overflowed.
    LiteralOk(x) => bfloat16_convert(x, false, text)
    LiteralOverflow(x) => bfloat16_convert(x, true, text)
  }
}

///|
fn bfloat16_convert(x : Double, overflow : Bool, text : String) -> BitsOutcome {
  // The narrow first step is `Double -> Float`, and its overflow is invisible to
  // `of_f32`: an f32 infinity converts to a bfloat16 infinity *exactly*, so the
  // codec's `inexact` flag stays false. Diagnosing it must therefore look at what
  // the narrowing actually produced, not at a threshold guess — round-to-nearest
  // keeps values a little above binary32's max finite at that max finite, so a
  // `mag > max` test would be both wrong at the boundary and need an exact
  // 17-digit decimal constant.
  let narrowed = Float::from_double(x)
  if not(overflow) && narrowed.is_inf() && not(x.is_inf()) {
    let bits = if x < 0.0 { 0xFF80 } else { 0x7F80 }
    return BitsHex(
      hex_of_bytes(word_to_bytes(bits.to_uint(), 2)),
      binary32_overflow_note(text),
    )
  }
  // The parse-underflow note comes first: if the literal already collapsed to zero in
  // binary64, that is the rounding worth reporting, and the codec will have nothing
  // to add (BN-B10).
  if not(overflow) && x == 0.0 {
    let z = underflow_note(text)
    if z != "" {
      let conv = @lib.of_f32(narrowed, @lib.NearestEven)
      return BitsHex(hex_of_bytes(word_to_bytes(conv.bits.to_uint(), 2)), z)
    }
  }
  // The mirror of the binary32 overflow above (D3, 2026-11-13 audit): when the first
  // narrowing rounded a nonzero literal all the way to zero, `of_f32` receives an
  // exact zero and its `inexact` flag stays false, so `bits_note` had nothing to say
  // and `1e-46` printed the same `0000`, exit 0, empty stderr as `0`. The narrowing
  // is the step that lost the value, so the note has to be decided on it — the same
  // reasoning that made BN-B4 inspect `narrowed` rather than a magnitude threshold.
  if not(overflow) && narrowed == 0.0F && not(x == 0.0) {
    let conv = @lib.of_f32(narrowed, @lib.NearestEven)
    return BitsHex(
      hex_of_bytes(word_to_bytes(conv.bits.to_uint(), 2)),
      binary32_underflow_note(text),
    )
  }
  let conv = @lib.of_f32(narrowed, @lib.NearestEven)
  // The first step can also round to an ordinary finite binary32 value which is
  // then an exact bfloat16. Widening that Float back to Double is exact, so this
  // comparison detects the otherwise-hidden first step. NaN is excluded because
  // its payload is the codec's business, not a numeric inequality to diagnose.
  let first_narrowing_inexact = not(overflow) &&
    not(x.is_nan()) &&
    narrowed.to_double() != x
  let note = if first_narrowing_inexact {
    "rounded (inexact)"
  } else {
    bits_note(conv, overflow, text)
  }
  BitsHex(hex_of_bytes(word_to_bytes(conv.bits.to_uint(), 2)), note)
}

///|
/// The note for a literal that is finite in binary64 but infinite in binary32.
///
/// Worded in the same family as the binary64 overflow note so a caller matching on
/// "too large … infinity (inexact)" sees one pattern, and naming the limit that was
/// actually crossed — `binary32`, not `binary64`, because the binary64 value was
/// fine.
fn binary32_overflow_note(text : String) -> String {
  "'\{@lib.printable_text(text)}' is too large for binary32; rounded to infinity (inexact)"
}

///|
/// The note for a literal that is finite and nonzero in binary64 but whose first
/// narrowing (`Double -> Float`) already rounded it to zero.
///
/// Same family and same reasoning as `binary32_overflow_note` — name the limit that
/// was actually crossed, `binary32`, because the binary64 value was fine — and the
/// same reason for a note at all: `0000` alone is indistinguishable from a faithful
/// conversion of `0`, and `of_f32`'s `inexact` flag is silent here because the zero
/// it received really was exact.
fn binary32_underflow_note(text : String) -> String {
  "'\{@lib.printable_text(text)}' is too small for binary32; rounded to zero (inexact)"
}

///|
/// Whether this backend has a **separate stderr**.
///
/// Wasm GC does not: core's `console.mbt` says `eprintln` "Currently not
/// supported on Wasm-gc backend, will fallback to standard output". `bits`
/// writes exactly one line of hex to stdout and the rounding note to stderr, so
/// on wasm-gc `bitnum bits bfloat16 1e-46` printed two lines where the contract
/// promises one machinereadable hex value (2026-12-01 reproduction).
#cfg(target="wasm-gc")
fn backend_has_stderr() -> Bool {
  false
}

///|
#cfg(not(target="wasm-gc"))
fn backend_has_stderr() -> Bool {
  true
}

///|
/// Should an advisory note be written out? A note is redundant with the value
/// itself; corrupting the one authoritative hex line is not a trade worth making.
fn should_emit_note(has_stderr : Bool) -> Bool {
  has_stderr
}

///|
/// Gate for advisory notes, set once in `main`.
let note_enabled : Ref[Bool] = { val: true, }

///|
/// Print a `bits` outcome: the hex to stdout, the note to stderr, and the exit
/// code from what actually happened.
fn report_bits_outcome(outcome : BitsOutcome) -> Int32 raise {
  match outcome {
    BitsHex(hex, note) => {
      println(hex)
      if note != "" && note_enabled.val {
        eprintln("bitnum: note: \{note}")
      }
      EXIT_OK
    }
    BitsRejected(reason) => {
      eprintln(reason)
      EXIT_DATA
    }
  }
}

///|
/// Format a word as big-endian hex bytes, zero-padded to `width`.
fn word_to_bytes(word : UInt32, width : Int32) -> Bytes {
  let out = Array::make(width, b'\x00')
  let mut v = word
  let mut i = width - 1
  while i >= 0 {
    out[i] = (v & 0xFFU).to_byte()
    v = v >> 8
    i = i - 1
  }
  Bytes::from_array(out)
}

///|
/// Upper-case hex of a byte string, no separators.
fn hex_of_bytes(b : Bytes) -> String {
  let sb = StringBuilder()
  for i in 0..<b.length() {
    let v = b[i].to_int()
    sb.write_char(hex_char(v >> 4))
    sb.write_char(hex_char(v & 0xF))
  }
  sb.to_string()
}

///|
fn hex_char(n : Int32) -> Char {
  if n < 10 {
    Char::from_int('0'.to_int() + n)
  } else {
    Char::from_int('A'.to_int() + n - 10)
  }
}

///|
/// Four-digit hex of a 16-bit word.
fn hex16(bits : UInt16) -> String {
  hex_of_bytes(word_to_bytes(bits.to_uint(), 2))
}

///|
/// `bitnum table <format>` — the boundary value table.
///
/// Every row is produced by encoding a decoded value, so the table documents what
/// the format can represent. The note column is prose; the value column is the
/// standard's own to-scientific-string form.
fn cmd_table(format_name : String) -> Int32 raise {
  let fmt = match check_format(format_name) {
    Some(f) => f
    None => return EXIT_USAGE
  }
  let text = table_text(fmt) catch {
    e => {
      eprintln("bitnum: \{e.describe()}")
      return EXIT_DATA
    }
  }
  println(text)
  EXIT_OK
}

///|
/// The `table` report as the exact text the command prints.
///
/// Building the report as data is what makes it assertable. README.md and
/// docs/DEMO.md quote these blocks character for character, and until 2026-11-17
/// nothing compared them: `table` was the only subcommand with no whitebox test
/// at all (even `help`, which prints prose, had one), so a wrong or drifted row
/// could ship silently. `cmd/bitnum/table_wbtest.mbt` now asserts this text
/// against the blocks the two documents quote.
fn table_text(fmt : FormatName) -> String raise @lib.BitnumError {
  let lines : Array[String] = []
  match fmt {
    Binary16Fmt => {
      lines.push(
        "binary16 boundary values (IEEE 754-2008: s(1) e(5) m(10), bias 15)",
      )
      lines.push(
        @lib.pad_left("bits", 6) +
        "  " +
        @lib.pad_right("class", 10) +
        "  value",
      )
      let rows : Array[(UInt16, String)] = [
        (0x0000, "zero"),
        (0x8000, "negative zero"),
        (0x0001, "min subnormal, 2^-24"),
        (0x03FF, "max subnormal"),
        (0x0400, "min normal, 2^-14"),
        (0x3C00, "one"),
        (0x3555, "one third, rounded"),
        (0x7BFF, "max finite, 65504"),
        (0x7C00, "+infinity"),
        (0xFC00, "-infinity"),
        (0x7E00, "quiet NaN, zero payload"),
      ]
      for row in rows {
        let (bits, note) = row
        let d = @lib.Binary16::decode(bits)
        lines.push(
          hex16(bits) +
          "  " +
          @lib.pad_right(d.kind.label(), 10) +
          "  " +
          @lib.pad_left(@lib.binary16_value_text(bits), 12) +
          "   (" +
          note +
          ")",
        )
      }
    }
    Bfloat16Fmt => {
      lines.push(
        "bfloat16 boundary values (high 16 bits of binary32: s(1) e(8) m(7), bias 127)",
      )
      lines.push(
        @lib.pad_left("bits", 6) +
        "  " +
        @lib.pad_right("class", 10) +
        "  value",
      )
      let rows : Array[(UInt16, String)] = [
        (0x0000, "zero"),
        (0x8000, "negative zero"),
        (0x0001, "min subnormal, 2^-133"),
        (0x007F, "max subnormal"),
        (0x0080, "min normal, 2^-126"),
        (0x3F80, "one"),
        (0x4000, "two"),
        (0x7F7F, "max finite"),
        (0x7F80, "+infinity"),
        (0xFF80, "-infinity"),
        (0x7FC0, "quiet NaN, zero payload"),
      ]
      for row in rows {
        let (bits, note) = row
        let d = @lib.BFloat16::decode(bits)
        lines.push(
          hex16(bits) +
          "  " +
          @lib.pad_right(d.kind.label(), 10) +
          "  " +
          @lib.pad_left(@lib.bfloat16_value_text(bits), 12) +
          "   (" +
          note +
          ")",
        )
      }
    }
    DecimalFmt(f) => {
      lines.push(
        "\{f.name()} boundary values (DPD: \{f.bits()} bits, \{f.digits()} digits, bias \{f.bias()})",
      )
      let max_coef = max_coefficient(f)
      let largest = @lib.Decimal::make(
        false,
        max_coef,
        f.max_exponent_for(max_coef),
      )
      let rows : Array[(@lib.Decimal, String)] = [
        (@lib.Decimal::zero(false, f.etin_y()), "zero at Etiny"),
        (@lib.Decimal::zero(true, 0), "negative zero"),
        (
          @lib.Decimal::make(false, @bigint.BigInt::from_int(1), f.etin_y()),
          "smallest subnormal",
        ),
        (
          @lib.Decimal::make(false, @bigint.BigInt::from_int(1), f.emin()),
          "smallest normal",
        ),
        (@lib.Decimal::make(false, @bigint.BigInt::from_int(1), 0), "one"),
        (
          @lib.Decimal::make(true, @bigint.BigInt::from_int(1), 0),
          "negative one",
        ),
        (@lib.Decimal::make(false, max_coef, 0), "largest coefficient"),
        (largest, "largest finite"),
        (@lib.Decimal::infinity(false), "+infinity"),
        (@lib.Decimal::infinity(true), "-infinity"),
        (@lib.Decimal::nan(false, @bigint.BigInt::from_int(0)), "quiet NaN"),
        // BN-34: the note said `payload 999` while the coefficient was `999`, and
        // those are two different payloads. A NaN's coefficient continuation holds
        // *DPD digits* (IEEE 754-2008 §3.5.2), so the bits the encoder writes for a
        // coefficient of 999 are the DPD code of the digits `999` — `0x0FF` — which
        // the `value` column then correctly renders back as `NaN999`. The row used to
        // print `0x3E7` (the integer 999 in hex) beside `NaN767` (what `0x3E7`
        // decodes to) and a note naming 999: three statements for two payloads. The
        // note now names the payload the `value` column shows, derived from that same
        // column rather than authored beside it, so the halves cannot drift apart.
        (@lib.Decimal::nan(false, @bigint.BigInt::from_int(999)), ""),
      ]
      lines.push(
        @lib.pad_right("hex", f.hex_width()) +
        "  " +
        @lib.pad_right("class", 10) +
        "  value",
      )
      for row in rows {
        let (v, note) = row
        let bytes = f.encode_bytes(v)
        // BN-34: the two halves of a NaN row must name the same payload. The
        // `value` column is the rendering of the bits on the wire; a note that
        // also claims a payload is derived from that same column, never authored
        // by hand beside it. That is what let `0x3E7` sit next to `NaN767` and a
        // note saying 999: three statements, two payloads.
        let value_text = decimal_value_text(f, v)
        let shown_note = if note == "" && v.is_nan() {
          "quiet NaN, payload " + nan_digits_of(value_text)
        } else {
          note
        }
        lines.push(
          hex_of_bytes(bytes) +
          "  " +
          @lib.pad_right(v.kind.label(), 10) +
          "  " +
          // The same renderer `value` and `check` use, at the same width. The
          // width-less entry point prints a bare `NaN` by contract, so this column
          // used to drop the payload of every NaN row — invisible while the table had
          // only a zero-payload row (BN-21-2).
          @lib.pad_right(value_text, 26) +
          "  (" +
          shown_note +
          ")",
        )
      }
      lines.push("")
      lines.push(
        "Emax=\{f.emax()}  Emin=\{f.emin()}  Etiny=\{f.etin_y()}  Emax_top=\{f.emax_top()}",
      )
      // Two ceilings apply and the smaller wins, so both are printed rather than a
      // single misleading "max exponent" line:
      //   adjusted <= Emax   (why the largest finite sits at Emax - p + 1)
      //   exp_top  <= 2      (why zero and narrow coefficients cap at Emax_top)
      // They coincide at full precision, which is the coherence the format relies on.
      lines.push(
        "max exponent: \{f.emax()} with a \{f.digits()}-digit coefficient, \{f.emax_top()} for anything narrower (zero included)",
      )
    }
  }
  join_lines(lines)
}

///|
/// Join lines with `\n` and no trailing newline, so `println` adds exactly one —
/// which is what keeps the printed bytes identical to the previous
/// one-`println`-per-line version.

///|
/// The payload digits a `value` cell already shows, so a row's note can name the
/// same payload instead of guessing at it.
///
/// BN-34: the note used to be a literal `payload 999` written beside a coefficient
/// of `999`, while the column beside it showed `NaN767` for the same bits. The
/// digits are the authority — they come from DPD-decoding the field on the wire —
/// so everything else is read off them.
fn nan_digits_of(value_text : String) -> String {
  if value_text.has_prefix("sNaN") {
    value_text[4:].to_owned()
  } else if value_text.has_prefix("NaN") {
    value_text[3:].to_owned()
  } else {
    ""
  }
}

///|
/// Join lines with `\n` and no trailing newline, so `println` adds exactly one —
/// which is what keeps the printed bytes identical to the previous
/// one-`println`-per-line version.
fn join_lines(lines : Array[String]) -> String {
  let sb = StringBuilder()
  let mut first = true
  for l in lines {
    if not(first) {
      sb.write_char('\n')
    }
    first = false
    sb.write_string(l)
  }
  sb.to_string()
}

///|
/// `10^digits - 1` as a BigInt.
fn max_coefficient(f : @lib.DecimalFormat) -> BigInt {
  let ten = @bigint.BigInt::from_int(10)
  let p = ten.pow(@bigint.BigInt::from_int(f.digits()))
  p - @bigint.BigInt::from_int(1)
}

///|
/// `bitnum check <format> <hexbytes>`
///
/// Round-trip: decode the bytes, re-encode the value, compare byte for byte. Exit 1
/// when it does not hold. Two legal inputs fail this comparison for reasons that
/// are not defects, and each gets its own conclusion instead of a bare MISMATCH:
///
///   - a non-canonical DPD code, which the encoder can never produce (PLAN.md §4.4)
///   - the Infinity family, where the bits below the combination field carry no
///     value and are dropped on encode (BN-B2, PLAN.md §1.1)
///
/// Both keep exit 1: the check's contract is byte identity, and neither input is
/// byte-identical to what the encoder emits. What changes is that the output says
/// *which* bits were lost and why, so the failure cannot be read as a codec bug.
fn cmd_check(format_name : String, hex : String) -> Int32 raise {
  let fmt = match check_format(format_name) {
    Some(f) => f
    None => return EXIT_USAGE
  }
  match fmt {
    Binary16Fmt =>
      match expect_two_bytes(hex, "binary16") {
        Some(bits) => {
          let back = @lib.Binary16::decode(bits).encode()
          report_bits_check(hex16(bits), hex16(back), bits == back)
        }
        None => EXIT_DATA
      }
    Bfloat16Fmt =>
      match expect_two_bytes(hex, "bfloat16") {
        Some(bits) => {
          let back = @lib.BFloat16::decode(bits).encode()
          report_bits_check(hex16(bits), hex16(back), bits == back)
        }
        None => EXIT_DATA
      }
    DecimalFmt(f) => {
      let raw = match parse_decimal_hex(f, hex) {
        Some(r) => r
        None => return EXIT_DATA
      }
      let decoded = f.decode_raw(raw) catch {
        e => {
          eprintln("bitnum: \{e.describe()}")
          return EXIT_DATA
        }
      }
      if decoded.redundant_groups > 0 {
        println("in    \{f.to_hex(raw)}")
        println(
          "out   (no canonical bytes: \{decoded.redundant_groups} non-canonical DPD group(s))",
        )
        println("value \{decimal_value_text(f, decoded.value)}")
        println(
          "result: non-canonical input accepted — the encoder never emits redundant DPD codes, so this pattern has no canonical form (PLAN.md §4.4)",
        )
        return EXIT_DATA
      }
      let back = f.encode_raw(decoded.value) catch {
        e => {
          eprintln("bitnum: \{e.describe()}")
          return EXIT_DATA
        }
      }
      let same = back.compare(raw) == 0
      match classify_decimal_check(decoded, same) {
        CheckRoundTrip =>
          if decoded.value.kind.label() == "nan" ||
            decoded.value.kind.label() == "signaling-nan" {
            println("in    \{f.to_hex(raw)}")
            println("out   \{f.to_hex(back)}")
            println("value \{decimal_value_text(f, decoded.value)}")
            println("result: round-trip ok")
            EXIT_OK
          } else {
            report_bits_check(f.to_hex(raw), f.to_hex(back), true)
          }
        CheckInfinityPadding => {
          println("in    \{f.to_hex(raw)}")
          println("out   \{f.to_hex(back)}")
          println("value \{decimal_value_text(f, decoded.value)}")
          println(
            "result: infinity family — the bits below the combination field carry no value for Infinity, so the encoder writes only the canonical `11110` plus a zeroed exponent continuation; the value round-trips, those padding bits do not (PLAN.md §1.1, API.md §6)",
          )
          // Byte identity still fails, so the exit code stays 1: a scripted
          // caller that treats non-zero as "not byte-identical" keeps working.
          EXIT_DATA
        }
        CheckMismatch => report_bits_check(f.to_hex(raw), f.to_hex(back), false)
      }
    }
  }
}

///|
/// Which conclusion a decimal `check` run reaches.
///
/// The three cases are genuinely different questions, and folding them into one
/// boolean is what made BN-B2 read as a codec bug: "the bytes came back
/// different" is true for all of them, but only the last one is unexplained.
enum CheckVerdict {
  /// Bytes identical: the ordinary success.
  CheckRoundTrip
  /// Same datum, different bits, and the difference is bits that carry no value.
  CheckInfinityPadding
  /// Bytes differ with no benign explanation.
  CheckMismatch
}

///|
/// Classify a decimal `check` result. Pure, so the classification can be tested
/// without capturing stdout.
///
/// `same` is byte identity; `decoded` is what came back from the wire. Only the
/// Infinity branch can absorb a byte difference: for a finite datum every bit
/// below the combination field is part of the value (the exponent continuation
/// and the DPD groups), and for a NaN it is the payload, which `encode_raw`
/// preserves. Infinity is the one class where the standard says the rest of the
/// pattern is ignored — `decode_raw` already relies on that to accept `0x79`
/// through `0x7B` (API.md §6).
fn classify_decimal_check(
  decoded : @lib.DecodedDecimal,
  same : Bool,
) -> CheckVerdict {
  if same {
    CheckRoundTrip
  } else if decoded.value.kind == @lib.DInfinity {
    CheckInfinityPadding
  } else {
    CheckMismatch
  }
}

///|
/// The `value` line a decimal `check` report prints: the datum in the standard's
/// *to-scientific-string*, at the format's own coefficient-continuation width.
///
/// `check` emitted this through `to_scientific_string` — the width-less entry
/// point, whose contract (API.md, `Decimal::to_scientific_string`) is that a NaN
/// payload comes out as the raw continuation integer because no width is at hand.
/// `check` *does* have the width: `f` is right there. So for every NaN whose
/// payload is non-zero the report printed `value NaN` next to `in`/`out` lines
/// that had just round-tripped that payload byte for byte — the payload vanished
/// on the one line whose whole job is to say what round-tripped.
///
/// This is the same defect BN-18-1 fixed in `describe_decimal`, left standing on
/// the other rendering path. Both now go through the width-aware renderer, so the
/// two lines for one pattern read the same.
///
/// **The width argument is the coefficient continuation field**, same as
/// `describe_decimal` (round 21, 2026-11-28→29). This function passed
/// `nan_payload_bits()` — 25 / 57 / 119, i.e. `exp_cont + coef_cont - 1` — which is
/// how many bits of the pattern are payload but **not** how many bits the renderer
/// may read as digit groups. The renderer groups its width into 10-bit DPD triples,
/// so 25 gives it three groups for decimal32 and the third comes from the five bits
/// above the field. `bitnum check decimal32 7DFFFFFF` then printed
/// `value NaN891999999` while `bitnum value decimal32 7DFFFFFF` printed
/// `value=NaN999999` for the same pattern — two out of the four paths disagreeing.
/// `dsEncode.decTest` line `decs518` settles it: `#7fffffff` is `sNaN999999`,
/// six digits, because the payload lives in the 20-bit field (§3.5.2).
fn decimal_value_text(f : @lib.DecimalFormat, value : @lib.Decimal) -> String {
  value.to_scientific_string_of_width(f.coef_cont_bits()) catch {
    e => e.describe()
  }
}

///|
fn report_bits_check(
  input_hex : String,
  output_hex : String,
  same : Bool,
) -> Int32 {
  println("in    \{input_hex}")
  println("out   \{output_hex}")
  if same {
    println("result: round-trip ok")
    EXIT_OK
  } else {
    println("result: MISMATCH")
    EXIT_DATA
  }
}
