///|
/// The decimal triple of IEEE 754-2008 §3.5.2: `(sign, coefficient, exponent)`,
/// value `(-1)^sign x coefficient x 10^exponent`.
///
/// This type carries an *exact* triple and nothing else. There is no context, no
/// preferred exponent, no implicit rounding (PLAN.md §4.1): converting a number
/// that does not fit is a separate, explicit operation that either reports an
/// error or returns a rounded result flagged `inexact`, and those two outcomes
/// are never mixed.
///
/// `coefficient` is a `BigInt` because decimal128 holds 34 digits and the whole
/// point of the format is that those digits stay exact — narrowing to 64 bits
/// would make the format unimplementable, not merely inconvenient.

///|
/// Kind of decimal datum. Zero is not a separate variant: a finite datum with a
/// zero coefficient is a zero, and its sign and exponent are both observable in
/// the wire format, so folding it out would lose information.
///
/// The variant names carry a `D` prefix (`DInfinity`, `DNan`, ...) so they never
/// collide with binary16's `FloatClass` variants: both enums live in this package,
/// and an unqualified `Infinity` would be ambiguous at every use site.
#derive(Eq, Debug)
pub(all) enum DecimalKind {
  DFinite
  DInfinity
  DNan
  /// A NaN carrying diagnostic information (the trailing significand field).
  DSignalingNan
}

///|
/// Canonical spelling, for the CLI and for tests.
pub fn DecimalKind::label(self : DecimalKind) -> String {
  match self {
    DFinite => "finite"
    DInfinity => "infinity"
    DNan => "nan"
    DSignalingNan => "signaling-nan"
  }
}

///|
/// An exact decimal triple with its datum kind.
#derive(Eq, Debug)
pub(all) struct Decimal {
  negative : Bool
  coefficient : BigInt
  exponent : Int32
  kind : DecimalKind
}

///|
/// Build a finite triple. `coefficient` must be non-negative; the sign lives in
/// `negative`, as the standard requires (there is no negative coefficient).
pub fn Decimal::make(
  negative : Bool,
  coefficient : BigInt,
  exponent : Int32,
) -> Decimal raise BitnumError {
  if coefficient.compare_int(0) < 0 {
    // The payload must be a noun phrase: `describe()` wraps it in
    // "cannot represent … exactly", so a full sentence here grows an adverb
    // on its last word ("… lives in `negative` exactly"). This is the same
    // malformation BN-B9 removed from the lexical branch — a semantic
    // rejection keeps the rounding wrapper, but what it wraps has to complete
    // the sentence, not carry one of its own.
    raise InexactConversion(
      "a negative coefficient (the sign lives in `negative`)",
    )
  }
  Decimal::{ negative, coefficient, exponent, kind: DFinite, }
}

///|
/// A zero with an explicit exponent. The exponent is a parameter because each
/// wire format has its own preferred exponent for zero (`Etiny`, -95 / -383 /
/// -6176) and a bare `Decimal` is format-agnostic.
pub fn Decimal::zero(negative : Bool, exponent : Int32) -> Decimal {
  Decimal::{
    negative,
    coefficient: BigInt::from_int(0),
    exponent,
    kind: DFinite,
  }
}

///|
/// Positive or negative infinity.
pub fn Decimal::infinity(negative : Bool) -> Decimal {
  Decimal::{
    negative,
    coefficient: BigInt::from_int(0),
    exponent: 0,
    kind: DInfinity,
  }
}

///|
/// A quiet NaN with the given diagnostic payload (0 for a bare NaN).
pub fn Decimal::nan(negative : Bool, payload : BigInt) -> Decimal {
  Decimal::{ negative, coefficient: payload, exponent: 0, kind: DNan, }
}

///|
/// Whether this value is zero (finite with a zero coefficient).
pub fn Decimal::is_zero(self : Decimal) -> Bool {
  self.kind == DFinite && self.coefficient.is_zero()
}

///|
/// Whether the value is any kind of NaN.
pub fn Decimal::is_nan(self : Decimal) -> Bool {
  self.kind == DNan || self.kind == DSignalingNan
}

///|
/// Whether the sign bit is set. Distinct from "less than zero": -0 and -NaN both
/// report true.
pub fn Decimal::is_negative(self : Decimal) -> Bool {
  self.negative
}

///|
/// Decimal digit count of the coefficient; zero counts as one digit.
pub fn Decimal::digit_count(self : Decimal) -> Int32 {
  digit_count_big(self.coefficient)
}

///|
/// The *adjusted* exponent of §3.5.2: the exponent the value would have if its
/// coefficient were written with a single leading digit, i.e.
/// `exponent + digits - 1`. For zero (digit count 1) this equals the exponent,
/// which is what the standard specifies.
///
/// The sum is computed in `Int64` because it does not fit `Int32`: the container
/// holds any `Int32` exponent and a coefficient of up to 34 digits, so
/// `parse_decimal("10e2147483647")` has adjusted exponent `2147483648`. Computing
/// it in `Int32` wrapped that to `-2147483648`, which made the value compare
/// numerically equal to `1e-2147483648` and render as `1.0E-2147483648`.
pub fn Decimal::adjusted_exponent(self : Decimal) -> Int64 {
  self.exponent.to_int64() + self.digit_count().to_int64() - 1L
}

///|
/// Render in the standard's *to-scientific-string* form (§5.12.1).
///
/// The rule set is short, but every clause is load bearing:
///
///   - if `exponent <= 0` and `adjusted >= -6`: plain notation, inserting the
///     decimal point `-exponent` digits from the right (padding with zeros)
///   - otherwise: scientific notation, exactly one digit before the point, and an
///     explicit exponent sign
///
/// That is why `-7.50E-7` renders as `-7.50E-7` (adjusted is -7, below -6) while
/// `-0.00000750` renders as `-0.00000750` (adjusted is exactly -6, on the
/// boundary). Getting the boundary wrong is invisible until a full `dectest`
/// transcript is diffed, so `examples/vectors-decimal.tsv` carries the expected
/// text for all 568 vectors and this renderer is tested against that column.
///
/// A NaN payload is the one form whose digits depend on the *format*: it lives in
/// the coefficient continuation field, 20 bits wide in decimal32, 50 in decimal64
/// and 110 in decimal128, and §3.5.2 reads that whole fixed-width field as DPD
/// digit groups. So this entry point takes the width, and
/// `to_scientific_string` — for callers that only hold a `Decimal` — prints a
/// non-zero payload as the raw continuation integer instead.
pub fn Decimal::to_scientific_string_of_width(
  self : Decimal,
  coef_cont_bits : Int32,
) -> String raise BitnumError {
  match self.kind {
    DInfinity => if self.negative { "-Infinity" } else { "Infinity" }
    DNan => {
      let sign = if self.negative { "-" } else { "" }
      sign + "NaN" + nan_payload_digits(self.coefficient, coef_cont_bits)
    }
    DSignalingNan => {
      let sign = if self.negative { "-" } else { "" }
      sign + "sNaN" + nan_payload_digits(self.coefficient, coef_cont_bits)
    }
    DFinite => self.render_finite()
  }
}

///|
/// The standard's *to-scientific-string* for a datum whose format is not at hand.
///
/// The finite, zero and Infinity forms are width-independent, and so are NaN /
/// sNaN with a zero payload. A *non-zero* payload needs the format's field width
/// to be read as digits, which this entry point does not have; it prints the
/// payload as the raw continuation integer instead. `describe_decimal` — the only
/// caller that has a wire pattern — uses `to_scientific_string_of_width`.
///
/// This signature deliberately stays `-> String`, without `raise`: it is the
/// long-standing public entry point, and nothing in this body can fail.
/// `render_finite` is total, and `nan_payload_digits` — the only function here
/// that raises — is reached solely by the width-aware variant. A `raise` would
/// tax every downstream caller with a `try` for no behaviour gained, so
/// `api_signature_test.mbt` pins the signature in `pkg.generated.mbti`.
pub fn Decimal::to_scientific_string(self : Decimal) -> String {
  match self.kind {
    DInfinity => if self.negative { "-Infinity" } else { "Infinity" }
    DNan => if self.negative { "-NaN" } else { "NaN" }
    DSignalingNan => if self.negative { "-sNaN" } else { "sNaN" }
    DFinite => self.render_finite()
  }
}

///|
/// The finite branch of *to-scientific-string*, shared by both entry points.
fn Decimal::render_finite(self : Decimal) -> String {
  let sign = if self.negative { "-" } else { "" }
  if self.coefficient.is_zero() {
    render_zero(sign, self.exponent)
  } else {
    let digits = self.coefficient.to_string(radix=10)
    let n = digits.length()
    let exp = self.exponent
    // `adjusted = exponent + digits - 1`, from the digit count this function just
    // materialised. It used to call `adjusted_exponent()`, which recomputes the
    // count via `digit_count_big` — a second full decimal expansion of the same
    // coefficient on the one path whose entire job is to print it.
    let adjusted = self.exponent.to_int64() + n.to_int64() - 1L
    if exp <= 0 && adjusted >= -6L {
      if exp == 0 {
        sign + digits
      } else {
        let e = -exp
        if e >= n {
          // Fewer significant digits than the scale: pad with zeros.
          sign + "0." + String::make(e - n, '0') + digits
        } else {
          let cut = n - e
          sign + digits[0:cut].to_owned() + "." + digits[cut:].to_owned()
        }
      }
    } else {
      let mantissa = if n == 1 {
        digits
      } else {
        digits[0:1].to_owned() + "." + digits[1:].to_owned()
      }
      let exp_text = if adjusted >= 0 {
        "E+" + adjusted.to_string()
      } else {
        "E" + adjusted.to_string()
      }
      sign + mantissa + exp_text
    }
  }
}

///|
/// Zero needs its own renderer: the general path would treat its single `0` digit
/// as significant and collapse `0E+3` to `0`. The exponent is part of a zero's
/// identity in the wire format, so it has to survive rendering.
fn render_zero(sign : String, exponent : Int32) -> String {
  if exponent == 0 {
    sign + "0"
  } else if exponent > 0 {
    sign + "0E+" + exponent.to_string()
  } else if exponent >= -6 {
    sign + "0." + String::make(-exponent, '0')
  } else {
    sign + "0E" + exponent.to_string()
  }
}

///|
/// The NaN payload suffix of the standard's *to-scientific-string*, as digits.
///
/// IEEE 754-2008 §3.5.2 puts a NaN's payload in the fields below the combination
/// field, and §5.12.1 writes a NaN as `NaN` followed by those digits: a zero
/// payload has no suffix at all, so `7C00000000000000` prints `NaN` while
/// `7C00000000000001` prints `NaN1`.
///
/// **The payload is stored one way and rendered another.** The decoder keeps it as
/// the raw integer of the coefficient continuation field, because that is what
/// `encode_raw` has to add back verbatim — a value round-trips bit-for-bit through
/// that number. But the standard reads those bits as **DPD-encoded decimal
/// digits**, so `0x49C5` is the payload `12345`, not `18885`. Official
/// `dectest` fixes both directions: `ddEncode.decTest` `decd545` maps `NaN12345`
/// to `#7c000000000049c5`, and `decd518` prints `#7fffffffffffffff` back as
/// `sNaN999999999999999`.
///
/// So the renderer has to translate: walk the continuation field in 10-bit DPD
/// groups, decode each to three digits, and drop leading zeros (the field is
/// fixed-width but the digits are not). A payload too wide to be a digit triple
/// group — which `encode_raw` already refuses to write, so it cannot arrive from
/// the wire — renders as `?` rather than silently as a different number.
fn nan_payload_digits(
  payload : BigInt,
  coef_cont_bits : Int32,
) -> String raise BitnumError {
  if payload.is_zero() {
    return ""
  }
  // The field is fixed-width per format (decimal32 20, decimal64 50, decimal128
  // 110 bits) and each 10-bit group is one DPD triple. The field is *not*
  // necessarily a multiple of 10, so pad on the left before grouping rather than
  // starting at the first set bit — `110` and `50` both divide by 10 only when
  // padded, and reading `0xFFFFF` as two groups loses a digit.
  let groups = (coef_cont_bits + 9) / 10
  let sb = StringBuilder()
  for gi in 0..<groups {
    let shift = (groups - 1 - gi) * 10
    let group = big_slice(payload, shift, 10).to_int()
    let (d1, d2, d3) = dpd_decode3(group)
    sb.write_string(d1.to_string())
    sb.write_string(d2.to_string())
    sb.write_string(d3.to_string())
  }
  // Fixed-width field, variable-width digits: `NaN1`, not `NaN000…001`.
  let raw = sb.to_string()
  let mut start = 0
  while start < raw.length() && raw.get_char(start) == Some('0') {
    start = start + 1
  }
  if start >= raw.length() {
    ""
  } else {
    raw.substring(start~)
  }
}

///|
/// Parse the standard's *to-number* form into an exact triple.
/// Accepts an optional sign, digits with an optional single decimal point, and an
/// optional `E`-exponent with an optional sign. Deliberately does **not** accept
/// `NaN` or `Infinity` (those are not numbers; the wire layer builds them from
/// fields), nor hex, nor underscores, nor whitespace. A parser that quietly
/// accepts more than the grammar makes a caller error indistinguishable from a
/// decoder bug.
pub fn parse_decimal(text : StringView) -> Decimal raise BitnumError {
  let s = text.to_owned()
  let n = s.length()
  if n == 0 {
    raise UnparsableInput(s, "empty input")
  }
  let mut i = 0
  let mut negative = false
  // `get_char` answers `None` for a code unit that is not a character — a lone
  // surrogate. Every read below asks "is this one of a few ASCII characters?",
  // so a missing character and a non-matching character are the same answer and
  // the walk stays total (2026-11-24 audit: `parse_decimal` kept the abort that
  // `from_hex` had already lost on 2026-11-23, because that fix stopped at one
  // entry point; `bitnum bits decimal32 <lone U+D800>` exited `-1073740791`).
  let first = s.get_char(0)
  if first == Some('-') {
    negative = true
    i = 1
  } else if first == Some('+') {
    i = 1
  }
  if i >= n {
    raise UnparsableInput(s, "sign with no digits")
  }
  let dsb = StringBuilder()
  let mut seen_point = false
  let mut frac_digits = 0
  while i < n {
    match s.get_char(i) {
      Some('.') => {
        if seen_point {
          raise UnparsableInput(s, "more than one decimal point")
        }
        seen_point = true
      }
      Some(c) if c >= '0' && c <= '9' => {
        dsb.write_char(c)
        if seen_point {
          frac_digits = frac_digits + 1
        }
      }
      // A lone surrogate lands here: not a digit, not a point, so the numeral
      // ends exactly where it would for any other junk character.
      _ => break
    }
    i = i + 1
  }
  let digit_text = dsb.to_string()
  if digit_text.length() == 0 {
    raise UnparsableInput(s, "no digits")
  }
  // The exponent of the triple is one number, not two: `0.01e-99` means
  // `(-2) + (-99)`. Both halves are accumulated in `Int64` because their sum can
  // legitimately leave `Int32` — `0.01e-2147483647` wants `-2147483649` — and an
  // `Int32` sum would wrap into a *plausible* exponent rather than an obviously
  // broken one (BN-B3). The parse therefore never produces a wrapped exponent;
  // it either fits or it is reported by value.
  let mut exponent64 = Int64::from_int(-frac_digits)
  if i < n {
    let c = s.get_char(i)
    if c != Some('e') && c != Some('E') {
      raise UnparsableInput(s, "junk after the number")
    }
    i = i + 1
    if i >= n {
      raise UnparsableInput(s, "exponent with no digits")
    }
    let mut exp_negative = false
    if i < n {
      let sc = s.get_char(i)
      if sc == Some('-') {
        exp_negative = true
        i = i + 1
      } else if sc == Some('+') {
        i = i + 1
      }
    }
    if i >= n {
      raise UnparsableInput(s, "exponent sign with no digits")
    }
    let esb = StringBuilder()
    while i < n {
      match s.get_char(i) {
        Some(dc) if dc >= '0' && dc <= '9' => {
          esb.write_char(dc)
          i = i + 1
        }
        _ => raise UnparsableInput(s, "junk after the exponent")
      }
    }
    let etext = esb.to_string()
    if etext.length() == 0 {
      raise UnparsableInput(s, "exponent with no digits")
    }
    let mag = digits_to_int64(etext, exp_negative)
    let signed = if exp_negative { -mag } else { mag }
    // The sum has to be *checked*, not merely compared. `digits_to_int64` bounds
    // `mag` to `Int64` — BN-B3 widened it there from `Int32`, which is exactly why
    // the pre-2026-11-17 comment here ("both operands are within `Int32`, so their
    // `Int64` sum cannot overflow either") stopped being true. With two or more
    // fractional digits and a magnitude of `Int64::MAX`, `exponent64 + signed`
    // left `Int64` and wrapped, and the report carried the **opposite sign** from
    // the input: `0.12e-9223372036854775807` printed `exponent
    // 9223372036854775807`, while the same magnitude without a fraction printed
    // the correct negative value.
    //
    // Only the negative direction can overflow — `exponent64` is `-frac_digits`
    // (never positive) and `signed <= Int64::MAX` — so one guard covers it. The
    // exact sum being below `Int64::MIN` already proves it is outside the
    // container, and the report saturates at that end with the input's own sign:
    // the same convention `digits_to_int64` uses for a magnitude too wide for
    // `Int64`, and the opposite of what the wrap produced.
    if signed < 0L && exponent64 < -9223372036854775807L - 1L - signed {
      raise UnbiasedExponentOutOfRange(
        -9223372036854775807L - 1L,
        -2147483648L,
        2147483647L,
      )
    }
    // Safe now: the guard above covers the only direction that can leave
    // `Int64`, and `exponent64 <= 0 <= signed` bounds the other side.
    let total = exponent64 + signed
    if total > 2147483647L || total < -2147483648L {
      raise UnbiasedExponentOutOfRange(total, -2147483648L, 2147483647L)
    }
    exponent64 = total
  }
  let coefficient = coefficient_of_digits(digit_text)
  Decimal::{
    negative,
    coefficient,
    exponent: exponent64.to_int(),
    kind: DFinite,
  }
}

///|
/// The coefficient of a validated digit run, as a `BigInt`.
///
/// **Deliberately `BigInt::from_string`, after measuring the alternative.** A digit
/// run of at most 34 characters fits a 128-bit word pair by construction
/// (`10^34 < 2^113`), so accumulating it in two `UInt64` locals and converting once
/// looks like the obvious win, and on `wasm` it is: 1M parses of the corpus took
/// 0.93 s through the pair against 1.34 s through `from_string`.
///
/// On `js` it is a 4× **loss**: 4.03 s against 1.00 s. `UInt64` is emulated on that
/// backend, so a loop of shifts and carries costs far more than the parser's own
/// path. A change that wins on one target and loses fourfold on another is not a
/// speed-up, it is a target-specific regression, so the pair route is not used here.
///
/// The name stays so the call site reads as a decision rather than an oversight, and
/// so the measurement above has somewhere to live.
fn coefficient_of_digits(digit_text : String) -> BigInt {
  BigInt::from_string(digit_text, radix=10)
}

///|
/// Whether two values are *numerically* equal, ignoring trailing-zero padding and
/// exponent representation. `1.0` and `1.00` are numerically equal but not
/// bit-identically equal as triples; the standard keeps them distinct, and so
/// does this package — which is why both comparisons exist and neither is called
/// just `equal`. Infinity compares by sign alone: its coefficient and exponent
/// carry no value, including in a hand-built public datum. NaN comparisons keep
/// their sign and diagnostic payload significant.
pub fn numerically_equal(a : Decimal, b : Decimal) -> Bool {
  if a.kind != b.kind {
    return false
  }
  match a.kind {
    DFinite => {
      if a.negative != b.negative && not(a.is_zero() && b.is_zero()) {
        return false
      }
      let av = strip_trailing_zeros(a.coefficient)
      let bv = strip_trailing_zeros(b.coefficient)
      if av.is_zero() && bv.is_zero() {
        return true
      }
      av.equal(bv) && a.adjusted_exponent() == b.adjusted_exponent()
    }
    DInfinity => a.negative == b.negative
    DNan | DSignalingNan =>
      a.negative == b.negative && a.coefficient.equal(b.coefficient)
  }
}

///|
/// Strip decimal trailing zeros from a coefficient.
fn strip_trailing_zeros(v : BigInt) -> BigInt {
  let mut r = v
  let ten = BigInt::from_int(10)
  while not(r.is_zero()) && BigInt::mod(r, ten).is_zero() {
    r = BigInt::div(r, ten)
  }
  r
}

///|
/// Convert an all-digit string to an `Int64` magnitude.
///
/// Hand-rolled rather than delegating to a library parser: the exponent text is
/// already known to be non-empty and all decimal digits (the scanner above rejects
/// anything else), so the only remaining concern is magnitude, and an explicit
/// bound says what happened instead of surfacing a library-specific error.
///
/// The bound is `Int64`, not `Int32`, because the magnitude and the signed value have
/// different ranges: `1e-2147483648` has an `Int32`-sized magnitude whose negation is
/// exactly `Int32::min`, and that is a value the triple can hold. Only the *signed
/// sum* is checked against `Int32`, so the scanner stays as permissive as the
/// container and the single, honest rejection comes from the arithmetic the audit
/// found broken (BN-B3).
///
/// `negative` is the input's own exponent sign. When the magnitude is too wide even
/// for `Int64` the report **saturates** to `Int64::MIN` / `Int64::MAX` with that
/// sign, and the bounds are the container's `[-2147483648, 2147483647]` — the real
/// bound this path is about. Reporting the scanned prefix instead (the pre-2026-11-12
/// wording `[0, 2147483647]` with a truncated magnitude) said nothing about the
/// container, and the test that locked it only asserted "no minus sign", which ruled
/// out negative lower bounds for the wrong reason.
fn digits_to_int64(text : String, negative : Bool) -> Int64 raise BitnumError {
  // The overflow test is written against the digit being folded in, not against a
  // constant: `acc * 10 + d > Int64::max` holds exactly when
  // `acc > (Int64::max - d) / 10`, and `d` is already in hand at the only place the
  // question can be asked. The earlier form compared `acc` with `Int64::max / 10`
  // *before* the fold, which is one too loose at the edge: `acc == 922337203685477580`
  // with `d == 8` computes `2^63`, wrapping to `Int64::min` — and from there the
  // remaining digits fold into a small number (`min * 10 == 0` mod `2^64`), so
  // `1e92233720368547758080` parsed as exponent `0` instead of being rejected, and
  // `1e9223372036854775808` reported the input's sign inverted.
  let mut acc : Int64 = 0L
  for i in 0..<text.length() {
    let c = text.get_char(i).unwrap()
    let d = Int64::from_int(c.to_int() - '0'.to_int())
    let room = (9223372036854775807L - d) / 10L
    if acc > room {
      // Far past `Int64`: saturate to the signed end of what the report can carry.
      let saturated = if negative {
        -9223372036854775807L - 1L
      } else {
        9223372036854775807L
      }
      raise UnbiasedExponentOutOfRange(saturated, -2147483648L, 2147483647L)
    }
    acc = acc * 10L + d
  }
  acc
}
