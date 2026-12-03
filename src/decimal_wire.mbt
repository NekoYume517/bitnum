///|
/// The DPD wire formats: decimal32, decimal64, decimal128 (IEEE 754-2008 §3.5.2).
///
/// Geometry (fitted from the official `dectest` vectors by `scripts/fit_comb.py`,
/// and re-derived independently by `scripts/decimal_ref.py`):
///
/// | format     | bits | exp cont | coef cont | digits | bias |
/// |------------|------|----------|-----------|--------|------|
/// | decimal32  |   32 |        6 |        20 |      7 |  101 |
/// | decimal64  |   64 |        8 |        50 |     16 |  398 |
/// | decimal128 |  128 |       12 |       110 |     34 | 6176 |
///
/// Layout, most significant bit first: sign(1), combination(5), exponent
/// continuation, coefficient continuation.
///
/// Combination field `G0G1G2G3G4`:
///
///   G0G1 = 00|01|10  ->  exponent top 2 bits = G0G1,  leading digit = G2G3G4
///   G0G1 = 11        ->  exponent top 2 bits = G2G3,  leading digit = 8 + G4
///   11110            ->  Infinity
///   11111            ->  NaN
///
/// The two `11` forms exist because digits 8 and 9 must not collide with the
/// Infinity/NaN patterns, so they spend the extra exponent prefix instead.
///
/// **NaN layout** (this is the part that is easy to get backwards). For a NaN the
/// combination field is `11111` and the bits below it are not an exponent: the
/// *first* bit below the combination is the signaling flag, and the rest is the
/// diagnostic payload. `dectest`'s `ddEncode.decTest` pins it down:
///
///   0x7C00000000000000 -> NaN     (signaling bit 0)
///   0x7E00000000000000 -> sNaN    (signaling bit 1)
///
/// That is the opposite of the binary formats, where the quiet bit is the *set*
/// one; a payload that looks right by analogy is wrong here.

///|
/// The three DPD decimal formats, with their geometry as data rather than as three
/// copies of the same code. A wrong constant in this table is silent, so
/// `geometry_is_consistent` recomputes every derived quantity and the tests assert
/// it.
#derive(Eq, Debug)
pub(all) enum DecimalFormat {
  Decimal32
  Decimal64
  Decimal128
}

///|
/// Wire width in bits.
pub fn DecimalFormat::bits(self : DecimalFormat) -> Int32 {
  match self {
    Decimal32 => 32
    Decimal64 => 64
    Decimal128 => 128
  }
}

///|
/// Wire width in bytes.
pub fn DecimalFormat::byte_width(self : DecimalFormat) -> Int32 {
  self.bits() / 8
}

///|
/// Exponent-continuation field width.
pub fn DecimalFormat::exp_cont_bits(self : DecimalFormat) -> Int32 {
  match self {
    Decimal32 => 6
    Decimal64 => 8
    Decimal128 => 12
  }
}

///|
/// Coefficient-continuation field width, in bits.
pub fn DecimalFormat::coef_cont_bits(self : DecimalFormat) -> Int32 {
  self.bits() - 1 - 5 - self.exp_cont_bits()
}

///|
/// Total decimal digits held, including the leading digit from the combination
/// field.
pub fn DecimalFormat::digits(self : DecimalFormat) -> Int32 {
  match self {
    Decimal32 => 7
    Decimal64 => 16
    Decimal128 => 34
  }
}

///|
/// Exponent bias.
pub fn DecimalFormat::bias(self : DecimalFormat) -> Int32 {
  match self {
    Decimal32 => 101
    Decimal64 => 398
    Decimal128 => 6176
  }
}

///|
/// Human-readable name, matching the CLI's `<format>` argument.
pub fn DecimalFormat::name(self : DecimalFormat) -> String {
  match self {
    Decimal32 => "decimal32"
    Decimal64 => "decimal64"
    Decimal128 => "decimal128"
  }
}

///|
/// Largest value the biased-exponent field can **hold**: `2^(exp_cont + 2) - 1`
/// (255 / 1023 / 16383). The `+2` is the two exponent bits carried inside the
/// combination field, so the biased exponent is `exp_cont + 2` bits wide overall.
///
/// The field is wider than the set of legal exponents, deliberately: its top is
/// the `111xx` combination, which is the Infinity / NaN branch. A *finite* datum
/// therefore stops at `3 * 2^exp_cont - 1` biased (`Emax_top + bias`: 191 / 767 /
/// 12287), and `max_exponent_for` is where that ceiling lives. `Emax + bias`
/// (197 / 782 / 12320) is neither: it is `Emax`'s own biased encoding, which **no
/// datum attains**, because reaching `Emax` needs `p` significant digits and
/// those digits push the exponent back below `Emax_top`.
///
/// This is the number `check_biased` reports, because that gate asks exactly one
/// question — does the biased value fit in the field? — and leaves the semantic
/// ceiling (which needs the digit count) to the gate after it.
pub fn DecimalFormat::biased_exponent_field_max(self : DecimalFormat) -> Int32 {
  (1 << (self.exp_cont_bits() + 2)) - 1
}

///|
/// Largest **legal** biased exponent for a finite datum, `Emax_top + bias`
/// (191 / 767 / 12287), which is `3 * 2^exp_cont - 1`.
///
/// Not `Emax + bias`: that value needs `exp_top == 3`, whose slot is the infinity
/// family, so no finite datum can carry it. The name says "max", and this is the
/// only number the word can mean.
pub fn DecimalFormat::biased_exponent_max(self : DecimalFormat) -> Int32 {
  self.emax_top() + self.bias()
}

///|
/// `Emax`. The standard fixes it from the bias and precision: `Emax = bias - p + 2`
/// with `p = digits`. Verified for all three formats by
/// `geometry_is_consistent`.
pub fn DecimalFormat::emax(self : DecimalFormat) -> Int32 {
  self.bias() - self.digits() + 2
}

///|
/// `Emin`: the smallest exponent for a number with a non-zero leading digit,
/// `1 - Emax`.
pub fn DecimalFormat::emin(self : DecimalFormat) -> Int32 {
  1 - self.emax()
}

///|
/// `Etiny`: exponent of the smallest subnormal, `Emin - (digits - 1)`, which equals
/// `-bias` for all three formats.
pub fn DecimalFormat::etin_y(self : DecimalFormat) -> Int32 {
  self.emin() - (self.digits() - 1)
}

///|
/// How many bits of a NaN pattern are payload, in total: everything below the
/// signaling flag, i.e. the exponent-continuation bits that follow it plus the
/// coefficient-continuation field.
///
/// **Read the name as "payload bit count", not "payload width".** Those are different
/// quantities and confusing them was a real defect (round 21, 2026-11-29): the
/// renderer takes a *digit-group* width and slices it into 10-bit DPD triples, so it
/// must be given `coef_cont_bits()` — the coefficient field. This function answers
/// "how many bits are payload", which is `(exp_cont - 1) + coef_cont`; the
/// `exp_cont - 1` part carries payload but forms no digit group, so handing this value
/// to the renderer reads bits above the field as a third group and prints digits that
/// were never encoded (`7DFFFFFF` -> `NaN891999999` instead of `NaN999999`).
///
/// The old name `nan_payload_bits` remains as a deprecated alias so external callers
/// keep compiling; it forwards here, so the two can never disagree.
pub fn DecimalFormat::payload_bit_count(self : DecimalFormat) -> Int32 {
  self.exp_cont_bits() + self.coef_cont_bits() - 1
}

///|
/// **Deprecated** (2026-11-29): use `payload_bit_count()`. Same value, same forwarding
/// body — kept only so the published name does not vanish from `pkg.generated.mbti`.
///
/// The name read like "the width to render a payload with", which is the coefficient
/// continuation field (`coef_cont_bits()`), not this number. `src/api_signature_test.mbt`
/// pins both names in `.mbti`, and `payload_bit_count_test.mbt` pins that they agree.
pub fn DecimalFormat::nan_payload_bits(self : DecimalFormat) -> Int32 {
  self.payload_bit_count()
}

///|
/// Largest exponent a datum may carry.
///
/// Two independent ceilings apply, and the answer is the smaller:
///
///  1. **Adjusted exponent.** The standard requires `adjusted <= Emax`, and
///     `adjusted = exponent + digits - 1`. So `exponent <= Emax - (digits - 1)`.
///     This is what makes `9999999E+90` the largest decimal32 rather than
///     `9999999E+96` — the latter would be `9.999999E+102`, past Emax.
///
///  2. **Combination field.** A biased exponent needs `exp_top <= 2` in the
///     `00/01/10` forms, and `exp_top <= 2` in the `11` form too (`exp_top == 3`
///     there produces `111xx`, and `11110`/`11111` are Infinity/NaN). Both forms
///     therefore top out at `3 * 2^exp_cont - 1` biased, i.e. `Emax_top`
///     (90 / 369 / 6111).
///
/// The two coincide at full precision — `Emax - (p - 1) == Emax_top` — which is
/// exactly why the format is coherent: reaching `Emax` requires p significant
/// digits, and those digits already force the exponent down to what the
/// combination field can hold. Below full precision the branch ceiling wins, which
/// is why `dectest` clamps `0e+10000` to `0E+90 / 0E+369 / 0E+6111` instead of to
/// `Emax`.
pub fn DecimalFormat::max_exponent_for(
  self : DecimalFormat,
  coefficient : BigInt,
) -> Int32 {
  let nd = if coefficient.is_zero() { 1 } else { digit_count_big(coefficient) }
  let by_adjusted = self.emax() - (nd - 1)
  if by_adjusted < self.emax_top() {
    by_adjusted
  } else {
    self.emax_top()
  }
}

///|
/// `Emax_top`: the largest exponent reachable, `3 * 2^exp_cont - 1 - bias`.
pub fn DecimalFormat::emax_top(self : DecimalFormat) -> Int32 {
  3 * (1 << self.exp_cont_bits()) - 1 - self.bias()
}

///|
/// Self-check of the geometry table. Called by the tests, not by the codecs: a
/// failed derivation means the table itself is wrong, and no amount of decoding
/// would reveal it.
pub fn DecimalFormat::geometry_is_consistent(self : DecimalFormat) -> Bool {
  if (self.digits() - 1) % 3 != 0 {
    return false
  }
  let groups = (self.digits() - 1) / 3
  if groups * 10 != self.coef_cont_bits() {
    return false
  }
  match self {
    Decimal32 =>
      self.biased_exponent_field_max() == 255 &&
      self.biased_exponent_max() == 191 &&
      self.emax() == 96 &&
      self.emin() == -95 &&
      self.etin_y() == -101 &&
      // `0e+10000` clamps to `0E+90` in dsBase.decTest.
      self.max_exponent_for(BigInt::from_int(0)) == 90
    Decimal64 =>
      self.biased_exponent_field_max() == 1023 &&
      self.biased_exponent_max() == 767 &&
      self.emax() == 384 &&
      self.emin() == -383 &&
      self.etin_y() == -398 &&
      // `0e+10000` clamps to `0E+369` in ddBase.decTest.
      self.max_exponent_for(BigInt::from_int(0)) == 369
    Decimal128 =>
      self.biased_exponent_field_max() == 16383 &&
      self.biased_exponent_max() == 12287 &&
      self.emax() == 6144 &&
      self.emin() == -6143 &&
      self.etin_y() == -6176 &&
      // `0e+10000` clamps to `0E+6111` in dqBase.decTest.
      self.max_exponent_for(BigInt::from_int(0)) == 6111
  }
}

///|
/// The result of decoding a wire pattern: the exact triple, plus how many
/// coefficient groups were redundant DPD codes.
///
/// Redundant codes are *accepted*, never rejected and never silently rewritten
/// (PLAN.md §1.2, §4.4). The count exists so a caller can audit an input the
/// encoder could never have produced — which is exactly what the 24 `dectest`
/// cases per format are.
#derive(Eq, Debug)
pub(all) struct DecodedDecimal {
  value : Decimal
  redundant_groups : Int32
}

///|
/// Decode wire bits into an exact triple.
///
/// `raw` is right-aligned in the low `bits` of a BigInt; anything above that is
/// rejected rather than truncated. That one convention lets a single function
/// serve all three formats without three copies of the same bit arithmetic.
pub fn DecimalFormat::decode_raw(
  self : DecimalFormat,
  raw : BigInt,
) -> DecodedDecimal raise BitnumError {
  let width = self.bits()
  let limit = BigInt::from_int(1) << width
  if raw.compare(limit) >= 0 {
    // Reported in **bits**, not through `TruncatedInput`: the caller supplied a bit
    // string and this check is about bit width, while `TruncatedInput` counts bytes
    // for the two entry points that really take bytes and hex digits. Sharing one
    // variant made the sentence say `need 32 bytes` about a 4-byte decimal32 — the
    // same one-wording-two-quantities defect BN-B5 removed from the two exponent
    // variants (2026-11-17 audit, BN-p).
    raise WirePatternTooWide(raw.bit_length(), width)
  }
  if raw.compare_int(0) < 0 {
    // Not a size question: a wire pattern is a non-negative integer, and the old
    // `TruncatedInput(width, -1)` said "need 32 bytes, got -1" — a byte count the
    // caller never wrote. By the BN-B9 split this is a computed quantity the API
    // understands and cannot represent, so it is a semantic rejection with a noun
    // phrase (`check_datum`'s two siblings use the same shape).
    //
    // `CombinationInvalid` was the variant the audit named for this; it is not used
    // because its wording is "invalid combination field 0x…" and a negative `raw`
    // has no combination field — describing 0x0 as the problem would repeat exactly
    // the "the field must name what it bounds" defect BN-B5 removed.
    raise InexactConversion(
      "a negative wire pattern (wire bits are non-negative)",
    )
  }
  // Past the two gates the pattern provably fits the format, so the field
  // arithmetic runs in a 128-bit word pair instead of eleven `big_slice` calls.
  self.decode_word(wire_from_bigint(raw))
}

///|
/// Decode a pattern already proven to be inside the format's width.
///
/// The public entry point's two gates (too wide, negative) are the only things this
/// does not repeat; every field read below is the same expression as before,
/// spelled on a word pair. `wire_slice`'s `offset` is `width - 6`, `width - 7` and
/// `coef_cont_bits()` — all non-negative because the narrowest format is 32 bits
/// wide — so no read here can leave the pair.
fn DecimalFormat::decode_word(
  self : DecimalFormat,
  w : Wire128,
) -> DecodedDecimal raise BitnumError {
  let width = self.bits()
  let negative = wire_slice(w, width - 1, 1) == 1UL
  let comb = wire_slice(w, width - 6, 5).to_int()

  if comb == 0x1E {
    return DecodedDecimal::{
      value: Decimal::infinity(negative),
      redundant_groups: 0,
    }
  }
  if comb == 0x1F {
    // Signaling flag sits immediately below the combination field; 0 = quiet.
    let signaling = wire_slice(w, width - 7, 1) == 1UL
    let payload = wire_to_bigint(wire_slice_word(w, 0, width - 7))
    let kind = if signaling { DSignalingNan } else { DNan }
    return DecodedDecimal::{
      value: Decimal::{ negative, coefficient: payload, exponent: 0, kind, },
      redundant_groups: 0,
    }
  }

  let (msd, exp_top) = if comb >> 3 == 0b11 {
    (8 + (comb & 1), (comb >> 1) & 0b11)
  } else {
    (comb & 0b111, comb >> 3)
  }
  let exp_cont = wire_slice(w, self.coef_cont_bits(), self.exp_cont_bits()).to_int()
  let biased = (exp_top << self.exp_cont_bits()) | exp_cont
  let exponent = biased - self.bias()

  let groups = (self.digits() - 1) / 3
  // The coefficient is assembled as text and parsed once.
  //
  // The obvious alternative — accumulate the digits as a number in the word pair,
  // which `10^34 < 2^113` makes possible — was measured and is **slower** here:
  // 100k `decimal128` decodes took 1.10 s through the pair against 0.85 s through
  // `BigInt::from_string` (in-process A/B, wasm). Three `wire_mul10_add` calls per
  // group, each returning a two-word struct, cost more than the one string build
  // and one `from_string` they replace. The pair earns its keep on the *field*
  // reads, where it replaces eleven `big_slice` allocations; it does not earn it on
  // a per-digit recurrence.
  let coef_sb = StringBuilder::new(capacity=self.digits())
  coef_sb.write_char(('0'.to_int() + msd).unsafe_to_char())
  let mut redundant = 0
  for gi in 0..<groups {
    let shift = (groups - 1 - gi) * 10
    let code = wire_slice(w, shift, 10).to_int()
    let (d1, d2, d3, is_redundant) = dpd_decode3_checked(code)
    if is_redundant {
      redundant = redundant + 1
    }
    coef_sb.write_char(('0'.to_int() + d1).unsafe_to_char())
    coef_sb.write_char(('0'.to_int() + d2).unsafe_to_char())
    coef_sb.write_char(('0'.to_int() + d3).unsafe_to_char())
  }
  let coefficient = BigInt::from_string(coef_sb.to_string(), radix=10)
  DecodedDecimal::{
    value: Decimal::{ negative, coefficient, exponent, kind: DFinite, },
    redundant_groups: redundant,
  }
}

///|
/// Encode an exact triple to wire bits.
///
/// Rejects, with the numbers that make the rejection actionable, a coefficient
/// with more digits than the format holds and an exponent outside the biased
/// range. It does **not** round, pad, or expand the coefficient — PLAN.md §1.3.
/// The distinction is real: `750` at exponent -2 is `-7.50`; quietly
/// reinterpreting it as `7500` at exponent -3 would print the same yet no longer
/// round-trip.
pub fn DecimalFormat::encode_raw(
  self : DecimalFormat,
  value : Decimal,
) -> BigInt raise BitnumError {
  wire_to_bigint(self.encode_word(value))
}

///|
/// The encoder's body, returning the pattern as a word pair.
///
/// `encode_raw` is this plus one conversion, and `encode_bytes` is this plus a
/// byte packing — so the pattern is assembled exactly once, in the container the
/// fields actually live in, and neither entry point round-trips it through
/// `BigInt` on the way out. Measured on `bits decimal64` over 1M literals: the
/// `BigInt` round trip was 0.7 µs of a 3.2 µs encode.
///
/// Every gate and every rejection lives here, unchanged: this is the same function
/// `encode_raw` used to be, with the four `match` arms building pairs instead of
/// `BigInt`s. The field ranges are disjoint by construction (`comb` at
/// `width - 6`, the exponent continuation below it, the DPD groups at the bottom),
/// so OR-ing is the addition the `BigInt` spelling performed and no carry can
/// cross a field.
fn DecimalFormat::encode_word(
  self : DecimalFormat,
  value : Decimal,
) -> Wire128 raise BitnumError {
  let width = self.bits()
  let comb_shift = width - 6
  let sign_word = if value.negative {
    wire_shl(wire_from_u64(1UL), width - 1)
  } else {
    wire_zero()
  }

  // One gate for all four kinds, before any wire shape is written: see
  // `check_datum`. A per-branch guard is what let the finite branch trust a
  // field the type never constrains.
  self.check_datum(value)

  match value.kind {
    DInfinity => wire_or(sign_word, wire_shl(wire_from_u64(0x1EUL), comb_shift))
    DNan =>
      wire_or(
        wire_or(sign_word, wire_shl(wire_from_u64(0x1FUL), comb_shift)),
        wire_from_bigint(value.coefficient),
      )
    DSignalingNan =>
      wire_or(
        wire_or(
          wire_or(sign_word, wire_shl(wire_from_u64(0x1FUL), comb_shift)),
          wire_shl(wire_from_u64(1UL), width - 7),
        ),
        wire_from_bigint(value.coefficient),
      )
    DFinite => {
      // `exponent + bias` is computed in `Int64`: a legal `Int32` exponent can
      // still push the biased value past `Int32` (`1e2147483647` wants
      // 2147483748), and wrapping there would report a plausible but unrelated
      // number (BN-B3).
      let biased = value.exponent.to_int64() + self.bias().to_int64()
      self.check_biased(biased)
      // The coefficient's decimal digits, built once. `nd` and the padded text are
      // two views of this one string: the count was previously obtained by
      // `max_exponent_for` → `digit_count_big` → a *second* `to_string(radix=10)`
      // of the same coefficient, so every encode paid for two decimal expansions
      // of a number it was about to expand anyway.
      let digits_text = if value.coefficient.is_zero() {
        ""
      } else {
        value.coefficient.to_string(radix=10)
      }
      let nd = if digits_text.length() == 0 { 1 } else { digits_text.length() }
      // The coefficient width is checked *before* the exponent ceiling, because the
      // two are independent obstacles and only one of them can be the reason a datum
      // does not fit. When the coefficient is wider than the container no exponent
      // can rescue it, while the derived ceiling `Emax - (nd - 1)` keeps sinking as
      // `nd` grows: at 199 digits it is `-102`, one below `Etiny`, so the exponent
      // branch reported the inverted range `[-101, -102]` and blamed the exponent
      // for a coefficient problem (D4, 2026-11-13 audit).
      let cap = self.digits()
      if nd > cap {
        raise CoefficientTooLarge(nd, cap)
      }
      // The same ceiling `max_exponent_for` computes, from the digit count already
      // in hand instead of re-deriving it from the coefficient.
      let by_adjusted = self.emax() - (nd - 1)
      let exp_limit = if by_adjusted < self.emax_top() {
        by_adjusted
      } else {
        self.emax_top()
      }
      if value.exponent > exp_limit {
        // The value being reported is the *true* exponent and the bounds are true
        // exponents too, so this must not reuse the biased wording (BN-B5).
        raise UnbiasedExponentOutOfRange(
          value.exponent.to_int64(),
          self.etin_y().to_int64(),
          exp_limit.to_int64(),
        )
      }
      let exp_top = (biased >> self.exp_cont_bits()).to_int()
      let exp_low = (biased & ((1L << self.exp_cont_bits()) - 1L)).to_int()
      let body = wire_shl(
        wire_from_u64(exp_low.to_uint64()),
        self.coef_cont_bits(),
      )
      if value.coefficient.is_zero() {
        // Zero's leading digit is 0, so the combination is `exp_top << 3` — legal
        // because the check above bounds `exp_top` at 2.
        let comb = exp_top << 3
        wire_or(
          wire_or(
            sign_word,
            wire_shl(wire_from_u64(comb.to_uint64()), comb_shift),
          ),
          body,
        )
      } else {
        // Left-pad to `cap` digits — as a *field offset*, not a new string. The
        // padding is *leading*, which is what the format has room for: trailing
        // zeros belong to the exponent, and adding them would change the triple
        // rather than widen the container.
        let pad = cap - nd
        // The leading digit is only meaningful because the coefficient has *no*
        // more than `cap` digits, and less is allowed: a short coefficient is
        // simply a value whose leading digits are zero, which is exactly what the
        // padding says. Trailing zeros, by contrast, are the exponent's job.
        let msd = padded_digit(digits_text, pad, 0)
        // `exp_top == 3` is unreachable for any legal datum — `max_exponent_for`
        // already rejected it above, for zero and for non-zero coefficients alike —
        // so the `11` branch below only ever runs with `exp_top` in `0..2`. There
        // is therefore no way to collide with `0x1E`/`0x1F` (Infinity/NaN) by
        // accident, and no defensive re-check is needed here.
        let comb = if msd <= 7 {
          (exp_top << 3) | msd
        } else {
          (0b11 << 3) | (exp_top << 1) | (msd - 8)
        }
        // The combination field is the one that reaches above bit 63 (for
        // decimal128 it starts at bit 122), so it is shifted as a pair. Doing it
        // through `to_uint64()` instead truncated it to zero, which is how a
        // `-0E-6176` came back as `+0E-6176` during the rewrite.
        let head = wire_shl(wire_from_u64(comb.to_uint64()), comb_shift)
        let tail = self.encode_dpd_groups_word(digits_text, pad)
        wire_or(wire_or(sign_word, head), wire_or(body, tail))
      }
    }
  }
}

///|
/// The single datum gate, run once at the top of `encode_raw` for **every**
/// kind.
///
/// `Decimal` has four public fields, so an argument to `encode_raw` is
/// caller-built data: nothing in the type stops a negative `coefficient`, and
/// the documented invariant ("`coefficient >= 0`, the sign lives in `negative`")
/// was enforced in `Decimal::make` only. The wire entry — the one place every
/// encoding actually passes through — had no such check on the finite branch,
/// while the two NaN branches checked their payload in a helper of their own.
/// Three copies of one judgement, one of them missing: a negative coefficient
/// therefore reached `digit_at`, where `'-'` reads as `-3`, and came back out as
/// a plausible but unrelated bit pattern (2026-11-17 audit, BN-c).
///
/// The gate is a rejection, not a normalisation: it never rewrites a field.
/// The noun inside the sentence names the field the kind actually uses — NaN and
/// sNaN spend the coefficient on the diagnostic payload (`check_payload`'s
/// wording, kept), everything else spends it on the significand.
fn DecimalFormat::check_datum(
  self : DecimalFormat,
  value : Decimal,
) -> Unit raise BitnumError {
  let is_nan = value.kind == DNan || value.kind == DSignalingNan
  if value.coefficient.compare_int(0) < 0 {
    // A value the API understands and cannot represent: by the BN-B9 split that
    // is `InexactConversion` with a noun phrase, so `describe()` can complete
    // the sentence. The NaN wording is *not* a new sentence — it is the one
    // `check_payload` already used, moved here so both kinds share the gate.
    if is_nan {
      raise InexactConversion(
        "a negative NaN payload (payloads are non-negative)",
      )
    }
    raise InexactConversion(
      "a negative coefficient (the sign lives in `negative`)",
    )
  }
  if is_nan {
    // The genuine width case keeps its variant and its numbers.
    let cap = self.payload_bit_count()
    if value.coefficient.compare(BigInt::from_int(1) << cap) >= 0 {
      raise NanPayloadTooLarge(value.coefficient.bit_length(), cap)
    }
  }
}

///|
/// Encode the `digits - 1` trailing digits into the coefficient continuation, as a
/// word pair.
///
/// The groups are laid down most significant first, so each step shifts the
/// accumulator left by ten and ORs in one code — the same `(acc << 10) + code`
/// recurrence the `BigInt` version used, with the addition replaced by an OR: the
/// incoming code is ten bits wide and the accumulator's low ten bits are zero after
/// the shift, so no carry can propagate and the two spellings are the same number.
///
/// **Two `UInt64` locals, not a `Wire128` accumulator.** The struct spelling
/// returns a fresh two-word value from every shift and every OR, and this loop is
/// eleven iterations of both — the same mistake that made a digit-parsing rewrite
/// 4.6× slower than the `BigInt` code it replaced. Written with locals the loop is
/// shifts and ORs on registers.
///
/// `pad` is how many leading zeros the field holds: the digits are read from
/// `digits_text` at `i - pad`, and the first `pad` positions read as the digit zero.
/// That is what the caller's `String::make(cap - nd, '0') + digits_text` used to
/// spell by building the padded string — one `String` allocation per encode for a
/// value that is usually already full width and needs no padding at all.
fn DecimalFormat::encode_dpd_groups_word(
  self : DecimalFormat,
  digits_text : String,
  pad : Int32,
) -> Wire128 {
  let groups = (self.digits() - 1) / 3
  let mut hi = 0UL
  let mut lo = 0UL
  for gi in 0..<groups {
    let start = 1 + gi * 3
    let code = dpd_encode3(
        padded_digit(digits_text, pad, start),
        padded_digit(digits_text, pad, start + 1),
        padded_digit(digits_text, pad, start + 2),
      )
      .to_uint()
      .to_uint64()
    // `(hi:lo) << 10`, then OR the code into the vacated low bits.
    hi = (hi << 10) | (lo >> 54)
    lo = (lo << 10) | code
  }
  { hi, lo, }
}

///|
/// The digit at field position `i` of a coefficient left-padded to full width with
/// `pad` zeros.
fn padded_digit(text : String, pad : Int32, i : Int32) -> Int32 {
  if i < pad {
    0
  } else {
    digit_at(text, i - pad)
  }
}

///|
/// The decimal value of the ASCII digit at `i`. Callers guarantee the character is
/// a digit.
///
/// `code_unit_at` rather than `get_char`: the text is a `String::make`-padded run of
/// ASCII digits this function itself built, so there is no surrogate pair to
/// resolve and `get_char` would run that test on every one of up to 34 digits. The
/// code unit of an ASCII digit is the digit, which is the whole reason the padding
/// and the digit run are ASCII.
fn digit_at(text : String, i : Int32) -> Int32 {
  text.code_unit_at(i).to_int() - '0'.to_int()
}

///|
/// Reject a biased exponent that does not fit the exponent field, naming the value
/// and both bounds (PLAN.md §5).
///
/// The bound is the **field capacity** (`2^(exp_cont + 2) - 1`), not `Emax + bias`:
/// this gate asks only whether the biased value fits in the bits, and everything it
/// admits is then judged on its merits by `max_exponent_for`, which owns the
/// semantic ceiling and prints the *true* exponent when that is what is wrong.
/// Narrowing this bound to `Emax_top + bias` would silence that second gate
/// entirely — the two ceilings would coincide — and would replace
/// `exponent 97 out of range [-101, 90]` with a biased number the caller never
/// wrote.
///
/// `biased` arrives as `Int64` because the caller's sum can leave `Int32`; the
/// bounds are positive and fit `Int32`, so `Int64` costs nothing here and buys the
/// difference between reporting `2147483748` and reporting a wrapped
/// `-2147483548` (BN-B3).
fn DecimalFormat::check_biased(
  self : DecimalFormat,
  biased : Int64,
) -> Unit raise BitnumError {
  let max = self.biased_exponent_field_max().to_int64()
  if biased < 0L || biased > max {
    raise ExponentOutOfRange(biased, 0L, max)
  }
}

///|
/// Encode to the format's natural byte string, big-endian: the wire order that the
/// standard's hex dumps and `dectest` use.
pub fn DecimalFormat::encode_bytes(
  self : DecimalFormat,
  value : Decimal,
) -> Bytes raise BitnumError {
  let w = self.encode_word(value)
  let nbytes = self.byte_width()
  // `BigInt::to_octets` emits most-significant byte first, which is already the
  // wire order (checked against dectest: `A2300000000003D0` starts with 0xA2), and
  // it is still what produces the bytes — but from the pair directly, so the
  // pattern is never converted to a `BigInt` just to be converted back.
  if w.hi == 0UL {
    BigInt::from_uint64(w.lo).to_octets(length=nbytes)
  } else {
    wire_to_bigint(w).to_octets(length=nbytes)
  }
}

///|
/// Decode from the format's natural byte string, big-endian.
///
/// The length must be **exactly** the format's width, not merely long enough
/// (BN-B13, 2026-11-11 audit). Repairing the check from `<` to `!=` is the same
/// call `from_hex` already makes, and for the same reason: a 9-byte buffer is not
/// "a decimal64 with padding", it is "not a decimal64". Before the change the
/// extra bytes were silently dropped and the first 8 decoded as if they were the
/// whole record — the one failure mode the project's own contract (`PLAN.md`
/// §1.2: never skip, pad, or mask) rules out. It is also the only place where the
/// two entry points disagreed, which `from_hex`'s comment claims cannot happen.
///
/// The bytes are assembled straight into a word pair rather than through a
/// `BigInt` accumulator: `(acc << 8) + byte` sixteen times was sixteen `BigInt`
/// shifts and adds, and a byte string of a fixed width needs neither.
pub fn DecimalFormat::decode_bytes(
  self : DecimalFormat,
  bytes : Bytes,
) -> DecodedDecimal raise BitnumError {
  let needed = self.byte_width()
  let got = bytes.length()
  if got != needed {
    raise TruncatedInput(needed, got)
  }
  // `from_octets` reads the whole run limb-wise (one allocation, `needed / 8`
  // limbs), where the byte loop below would shift a `BigInt` once per byte.
  self.decode_raw(BigInt::from_octets(bytes))
}

///|
/// Number of hex digits a wire pattern occupies.
pub fn DecimalFormat::hex_width(self : DecimalFormat) -> Int32 {
  self.byte_width() * 2
}

///|
/// Format a wire pattern as upper-case hex, zero-padded to the format width.
///
/// `raw` is **clamped** into `[0, 2^bits - 1]` before formatting, because this
/// function returns a `String` and therefore cannot report a domain error: a
/// negative input used to come out as `00000-1F` (a hex number with a minus sign in
/// it) and a too-wide one as a string longer than the format's own width, i.e.
/// spellings that no `from_hex` would read back. Clamping is the container-limit
/// convention `low_mask64` documents — the low end pins to `0`, the high end to the
/// widest pattern of this width — and it is *not* an acceptance: every validating
/// entry point (`decode_raw`, `decode_bytes`, `from_hex`) still rejects the same
/// inputs with a variant and its numbers (2026-11-17 audit).
pub fn DecimalFormat::to_hex(self : DecimalFormat, raw : BigInt) -> String {
  let width = self.hex_width()
  let limit = BigInt::from_int(1) << self.bits()
  let clamped = if raw.compare_int(0) < 0 {
    BigInt::from_int(0)
  } else if raw.compare(limit) >= 0 {
    limit - BigInt::from_int(1)
  } else {
    raw
  }
  // Left as the `BigInt` spelling: measured in-process against the word-pair
  // renderer, this is 45.1 ms per 100k patterns and the pair version 77.8 ms — the
  // pair wins on field *reads*, where it replaces eleven allocations, and loses on
  // formatting, where `BigInt::to_string(radix=16)` is already one pass over the
  // limbs while `wire_from_bigint` plus a per-nibble `wire_slice` is two.
  let text = clamped.to_string(radix=16).to_lower()
  if text.length() >= width {
    text.to_upper()
  } else {
    (String::make(width - text.length(), '0') + text).to_upper()
  }
}

///|
/// Parse a hex string into wire bits. Rejects any length other than the format's
/// own, and any non-hex character, rather than skipping, masking, or padding it.
///
/// The length must be **exact**, not merely bounded above. A wire pattern is a
/// byte string: `A2300000000003D` is `A2300000000003D0` with a digit missing, and
/// right-aligning it into `0A2300000000003D` decodes a different number that
/// happens to look plausible. `decode_bytes` already refuses a short buffer with
/// `TruncatedInput`; this is the same rejection for the hex spelling of the same
/// input, so the two entry points cannot disagree (PLAN.md §1.2). `decode_bytes`
/// counts bytes, this entry counts hex digits; the shared sentence keeps both
/// numbers and stays unit-neutral (2026-11-23 audit) — the CLI translates the
/// pair into hex-digit terms at its boundary.
///
/// The check is `!=` rather than `<`: a string wider than the format is the same
/// class of error — it does not fit the container — and reporting both through
/// `TruncatedInput(width, got)` keeps one wording for "the size is wrong".
///
/// The walk is total (2026-11-23 audit). `get_char(i)` answers `None` for a
/// code unit that is a *lone* surrogate — one with no pair to decode with — and
/// the walk used to `unwrap()` that `None`, so such a string aborted the process
/// behind a signature that says `raise`. No well-formed text contains one (the
/// BMP sweep in `hex_scalar_sweep_test.mbt` is the reachable set), but a
/// Windows native `argv` does carry it through to this function, and
/// `Int::unsafe_to_char` builds one directly — "not reachable from text" is not
/// "cannot be constructed" for a `pub` function taking a `String`. A missing
/// character and a non-hex character are the same fact to a hex reader, so both
/// take the one existing rejection — the same shape as the CLI's `hex_digit`
/// (2026-11-17).
pub fn DecimalFormat::from_hex(
  self : DecimalFormat,
  text : String,
) -> BigInt raise BitnumError {
  let width = self.hex_width()
  if text.length() != width {
    raise TruncatedInput(width, text.length())
  }
  wire_to_bigint(wire_from_hex(text, width))
}
