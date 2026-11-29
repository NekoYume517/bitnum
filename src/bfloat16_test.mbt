///|
/// Exhaustive bfloat16 coverage: PLAN.md §8 requires all 65536 patterns and that
/// `to_f32` matches the high 16 bits of the binary32 pattern.
///
/// The round-trip is trivially true by construction (decode splits fields, encode
/// reassembles), so the interesting assertion is the widening: bfloat16 → binary32
/// must be *exact*, meaning the low 16 bits of the widening are zero and the high
/// 16 bits are the original pattern.

///|
test "bfloat16: all 65536 patterns decode->encode byte-identical" {
  let mut failures = 0
  let mut first_bad = -1
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = BFloat16::decode(bits)
    let back = d.encode()
    if back != bits {
      failures = failures + 1
      if first_bad < 0 {
        first_bad = i
      }
    }
  }
  inspect(failures, content="0")
  inspect(first_bad, content="-1")
}

///|
/// Widening is about *bits*, so it is asserted twice: once on the pattern the
/// widening is specified to produce (`to_f32_bits`, which no `Float` value ever
/// touches) and once on the `Float` that a caller actually gets. The second loop is
/// the one that catches a backend, and it has to speak each backend's dialect:
///
/// * wasm / wasm-gc — a reinterpreted sNaN survives as signaling, and the high 16
///   bits are the pattern.
/// * js — there is no f32, the value is a JS number, and for a *signaling* NaN
///   that route does not promise a bit pattern at all. Measured on `moonc
///   v1.0.0-rc1`, js, all 65536 patterns: whether an sNaN comes back as `want`
///   or as `want | quiet bit` depends on **execution, not on the pattern**. In one
///   run of the full suite `0x7F81` came back quieted (`0x7FC10000`) and its
///   mirror `0xFF81` came back untouched (`0xFF810000`); in a standalone sweep
///   all 126 came back quieted, fourteen passes in a row. Same bits, different
///   answer. So the js value route is asserted only for what it does promise:
///   every non-NaN and every quiet NaN is exact, and every sNaN stays a NaN with
///   its sign and its payload — the quiet bit is allowed to go either way.
///
/// The shift formula `((want & 0x7FFFFF) >> 1) | 0x7FC00000` was this test's js
/// expectation for a round. It matched **no** pattern and the test stayed green,
/// because a wrong rule also mismatches 126 times and 126 was the number it
/// asserted. Asserting a *count* for the js route is what hid both that and the
/// execution-dependence above; the route is now checked against an invariant.
///
/// Measured on `moonc v1.0.0-rc1` (2026-11-30 toolchain 1.0 audit, BN-p); the split
/// is not new in 1.0 — `0.1.20261117` has it too.
test "bfloat16: to_f32 equals the pattern in the high 16 bits" {
  let mut pattern_bad = 0
  let mut value_bad = 0
  let mut sNaN_shape_bad = 0
  let mut low_dirty = 0
  let j = js_value_route_quiets_nans()
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = BFloat16::decode(bits)
    let want = bits.to_uint() << 16
    if d.to_f32_bits() != want {
      pattern_bad = pattern_bad + 1
    }
    // Read through `f32_pattern`, the library's own reading: on js a value is a JS
    // number already, so this is `reinterpret_as_uint`; on wasm it is the value as
    // stored. Reading the raw value here would compare `reinterpret_as_uint` on wasm
    // against `f32_pattern` on js — two different functions.
    let u = f32_pattern(d.to_f32())
    if (u & 0xFFFF) != 0 {
      low_dirty = low_dirty + 1
    }
    let signaling = d.kind == Nan && (d.significand & 0x40) == 0
    if signaling {
      // The one invariant every backend keeps: the value comes back as exactly
      // `want` or `want` with the quiet bit (binary32 bit 22) set. That already
      // says sign, exponent and the 7 payload bits are untouched and nothing
      // else moved. A third shape — dropped payload, flipped sign, a shift —
      // is a defect on any backend.
      if u != want && u != (want | 0x00400000U) {
        sNaN_shape_bad = sNaN_shape_bad + 1
      }
      // wasm / wasm-gc keep the pattern exactly, so there the quiet bit is not
      // free: `u` must be `want`. On js there is nothing left to assert here —
      // "equal after masking out bit 22" is *implied* by the shape check above
      // (`u == want` or `u == want | bit22`), so it could never fail; that
      // branch was deleted rather than left looking like a second judgement.
      if !j && u != want {
        value_bad = value_bad + 1
      }
    } else if u != want {
      // Non-NaN and quiet NaN: exact on every backend. This is the part of the
      // js route that *is* a promise, 65536 - 126 patterns.
      value_bad = value_bad + 1
    }
  }
  inspect(pattern_bad, content="0")
  // 0 on wasm / wasm-gc, where both routes are required to agree bit for bit.
  // On js this counter does not participate: what js promises about a signaling
  // NaN is the shape checked by `sNaN_shape_bad` (want, or want with the quiet
  // bit), not a fixed pattern.
  inspect(value_bad, content="0")
  inspect(sNaN_shape_bad, content="0")
  inspect(low_dirty, content="0")
}

///|
/// The two formulas are different rules, not two spellings of one — so that the
/// retired shift formula cannot come back as the js expectation by coincidence.
/// Neither is *the* js rule (see the test above); the point is only that they
/// disagree, on the pattern the old comment used as its example.
test "bfloat16: the retired shift formula is not the quiet-in-place rule" {
  let want = 0x7F81U << 16
  inspect(want | 0x00400000, content="2143354880")
  inspect(((want & 0x007FFFFF) >> 1) | 0x7FC00000, content="2143322112")
  assert_true((want | 0x00400000) != (((want & 0x007FFFFF) >> 1) | 0x7FC00000))
}

///|
/// Whether building a binary32 signaling NaN and reading it back as a `Float`
/// survives as signaling in this backend — the one fact the bfloat16 widening tests
/// would otherwise be asserting in the backend's name.
///
/// wasm/wasm-gc: yes, the reinterpret is a load. js: no, because the value is a JS
/// number before it is ever a float32 (2026-11-30 toolchain 1.0 audit, BN-p).
fn js_value_route_quiets_nans() -> Bool {
  f32_pattern(Float::reinterpret_from_uint(0x7F810000U)) != 0x7F810000
}

///|
test "bfloat16: widening carries every pattern back, quieting signaling NaNs" {
  // Widening puts the 7 stored bits at the top of binary32's 23-bit field, so 16
  // low bits are zero and re-narrowing drops no payload — `inexact` is false
  // everywhere. The only patterns whose bits change are the *signaling* NaNs
  // (quiet bit clear): narrowing sets the quiet bit, per IEEE 754 §6.2. That is
  // not a loss of information, so it is not "inexact", and conflating the two
  // would make the flag unusable.
  let mut unchanged = 0
  let mut quieted = 0
  let mut inexact_any = 0
  let mut unexpected = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = BFloat16::decode(bits)
    let conv = of_f32(d.to_f32(), NearestEven)
    if conv.inexact {
      inexact_any = inexact_any + 1
    }
    if conv.bits.to_uint() == bits.to_uint() {
      unchanged = unchanged + 1
    } else if d.kind == Nan && (d.significand & 0x40) == 0 {
      // Signaling NaN in, quiet NaN out, payload untouched: only bit 6 was set.
      let expected = bits.to_uint() | 0x40
      if conv.bits.to_uint() == expected {
        quieted = quieted + 1
      } else {
        unexpected = unexpected + 1
      }
    } else {
      unexpected = unexpected + 1
    }
  }
  // 126 signaling NaNs = 2 signs x 63 payloads; the other 65410 are unchanged.
  inspect(unchanged, content="65410")
  inspect(quieted, content="126")
  inspect(inexact_any, content="0")
  inspect(unexpected, content="0")
}

///|
test "bfloat16: class partition covers all 65536 patterns" {
  let mut zero = 0
  let mut sub = 0
  let mut normal = 0
  let mut inf = 0
  let mut nan = 0
  for i in 0..<65536 {
    match BFloat16::decode(i.to_uint16()).kind {
      Zero => zero = zero + 1
      Subnormal => sub = sub + 1
      Normal => normal = normal + 1
      Infinity => inf = inf + 1
      Nan => nan = nan + 1
    }
  }
  // 2 zeros, 2*127 subnormals, 2*254*128 normals, 2 infinities, 2*127 NaNs.
  inspect(zero, content="2")
  inspect(sub, content="254")
  inspect(normal, content="65024")
  inspect(inf, content="2")
  inspect(nan, content="254")
}

///|
test "bfloat16: PLAN.md §3 anchors" {
  let one = BFloat16::decode(0x3F80).to_f32().to_double()
  let d1 = one - 1.0
  assert_true(d1.abs() < 0.0000000000001)
  let two = BFloat16::decode(0x4000).to_f32().to_double()
  let d2 = two - 2.0
  assert_true(d2.abs() < 0.0000000000001)
  inspect(BFloat16::decode(0x7F80).kind.label(), content="infinity")
  inspect(BFloat16::decode(0xFF80).kind.label(), content="infinity")
  inspect(BFloat16::decode(0xFF80).sign, content="1")
  inspect(BFloat16::decode(0x7FC0).kind.label(), content="nan")
  // 0x0001 = 2^-133, the smallest subnormal.
  let tiny = BFloat16::decode(0x0001).to_f32().to_double()
  inspect(BFloat16::decode(0x0001).kind.label(), content="subnormal")
  let dt = tiny - pow2_exact(-133)
  assert_true(dt.abs() < 0.0000000000000000000000000000000000000000001)
}

///|
test "bfloat16: widening is idempotent under both narrowing functions" {
  // On values that are *already* bfloat16, truncation and rounding must agree —
  // that is what makes the two genuinely different only on inputs that need
  // narrowing. Infinities and NaNs are included because those are exactly the
  // classes a naive truncation gets wrong.
  //
  // `of_f32` takes a `Float`, so this loop must hand it one. On every backend but
  // the JS one that `Float` is the pattern itself; on JS a `Float` built from a
  // signaling NaN carries the quiet bit by the time it arrives (the value went
  // through a JS number), which changes the count by exactly those 126 patterns
  // and would turn the assertion into a backend assertion. So the `Float` is
  // built *from the widening of a non-signaling pattern*, while the count still
  // runs over all 65536: entry `i` feeds `of_f32` the value that `i` widens to,
  // with the quiet bit forced on for the 126 signaling NaNs. Both functions then
  // receive the same datum bit-for-bit, and the 126/65410 split measures the two
  // *narrowing functions*, which is the claim this test is for. The strict
  // pattern equality is `to_f32_bits`'s job, asserted in the exhaustive test above,
  // and the "%{d}" below records that the two spellings agree everywhere else.
  let mut differ = 0
  let mut agree = 0
  let mut strict_pattern_differs = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = BFloat16::decode(bits)
    let raw = d.to_f32_bits()
    let quiet = if d.kind == Nan && (d.significand & 0x40) == 0 {
      raw | 0x400000
    } else {
      raw
    }
    let f = Float::reinterpret_from_uint(quiet)
    if truncate_round_differ(f) {
      differ = differ + 1
    } else {
      agree = agree + 1
    }
    if raw != quiet {
      strict_pattern_differs = strict_pattern_differs + 1
    }
  }
  inspect(differ, content="0")
  inspect(agree, content="65536")
  inspect(strict_pattern_differs, content="126")
}

///|
test "bfloat16: truncation error is bounded by one ulp, rounding by half" {
  // 1.0 + 2^-8 is exactly halfway between two bfloat16 values; truncation drops
  // toward zero while nearest-even keeps 1.0 (even significand).
  let halfway = Float::reinterpret_from_uint(0x3F808000U)
  let t = of_f32_truncate(halfway)
  let r = of_f32_round(halfway).bits
  inspect(t, content="16256")
  inspect(r, content="16256")
  assert_true(not(truncate_round_differ(halfway)))
  // Just above the halfway point: rounding must move up, truncation must not.
  let above = Float::reinterpret_from_uint(0x3F808001U)
  inspect(of_f32_truncate(above), content="16256")
  inspect(of_f32_round(above).bits, content="16257")
  assert_true(truncate_round_differ(above))
  // Just below the halfway point: both stay put.
  let below = Float::reinterpret_from_uint(0x3F807FFFU)
  inspect(of_f32_truncate(below), content="16256")
  inspect(of_f32_round(below).bits, content="16256")
}

///|
test "bfloat16: truncating a NaN keeps it a NaN, truncating infinity keeps it infinity" {
  // A binary32 NaN whose payload lives entirely in the discarded low 16 bits
  // would truncate into an infinity — that is the one place truncation can
  // change the datum class, and it must not.
  let nan_low_payload = Float::reinterpret_from_uint(0x7F800001U)
  inspect(nan_low_payload.is_nan(), content="true")
  let t = of_f32_truncate(nan_low_payload)
  inspect(BFloat16::decode(t).kind.label(), content="nan")
  inspect(t, content="32704")
  // And a NaN with payload bits that survive truncation keeps them.
  let nan_high_payload = Float::reinterpret_from_uint(0x7FC02000U)
  let t2 = of_f32_truncate(nan_high_payload)
  inspect(t2.to_uint(), content="32704")
  inspect(BFloat16::decode(t2).kind.label(), content="nan")
}

///|
test "bfloat16: regression — truncating infinity must not produce a NaN" {
  // The bug: the class test looked at the *truncated* pattern, where an
  // infinity (0x7F800000) and a payload-starved NaN both show `sig == 0`, so
  // +Infinity truncated to 0x7FC0 — a NaN. Now the test is on the source value.
  let pos_inf = Float::reinterpret_from_uint(0x7F800000U)
  let neg_inf = Float::reinterpret_from_uint(0xFF800000U)
  inspect(of_f32_truncate(pos_inf), content="32640")
  inspect(of_f32_truncate(neg_inf), content="65408")
  inspect(
    BFloat16::decode(of_f32_truncate(pos_inf)).kind.label(),
    content="infinity",
  )
  inspect(
    BFloat16::decode(of_f32_truncate(neg_inf)).kind.label(),
    content="infinity",
  )
  inspect(BFloat16::decode(of_f32_truncate(neg_inf)).sign, content="1")
  // Exactly-representable finite values must survive truncation untouched too.
  // `Double::to_float` was removed from core; 1.0f is exact either way.
  let one : Float = 1.0
  inspect(of_f32_truncate(one), content="16256")
  inspect(BFloat16::decode(of_f32_truncate(one)).kind.label(), content="normal")
}

///|
test "bfloat16: overflow modes" {
  // 3.4e38 is above the largest finite bfloat16; nearest modes go to infinity,
  // inward-directed modes go to max finite.
  let big = Float::reinterpret_from_uint(0x7F7FFFFFU)
  inspect(of_f32(big, NearestEven).bits.to_uint(), content="32640")
  inspect(of_f32(big, NearestAway).bits.to_uint(), content="32640")
  inspect(of_f32(big, TowardZero).bits.to_uint(), content="32639")
  inspect(of_f32(big, TowardPositive).bits.to_uint(), content="32640")
  inspect(of_f32(big, TowardNegative).bits.to_uint(), content="32639")
  let neg_big = Float::reinterpret_from_uint(0xFF7FFFFFU)
  inspect(of_f32(neg_big, TowardZero).bits.to_uint(), content="65407")
  inspect(of_f32(neg_big, TowardPositive).bits.to_uint(), content="65407")
  inspect(of_f32(neg_big, TowardNegative).bits.to_uint(), content="65408")
}

///|
test "bfloat16: binary32 subnormal rounds into bfloat16 zero, inexact" {
  // The smallest binary32 subnormal is 2^-149, far below bfloat16's 2^-133
  // quantum. It must become zero and say so.
  let tiny = Float::reinterpret_from_uint(0x00000001U)
  let conv = of_f32(tiny, NearestEven)
  inspect(conv.bits.to_uint(), content="0")
  inspect(conv.inexact, content="true")
  // Signed zero is still distinguished.
  let ntiny = Float::reinterpret_from_uint(0x80000001U)
  let cneg = of_f32(ntiny, NearestEven)
  inspect(cneg.bits.to_uint(), content="32768")
  inspect(cneg.inexact, content="true")
}

///|
test "bfloat16: binary32 zero stays exact signed zero" {
  let zero : Float = 0.0
  inspect(of_f32(zero, NearestEven).bits.to_uint(), content="0")
  inspect(of_f32(zero, NearestEven).inexact, content="false")
  let nz = of_f32(Float::reinterpret_from_uint(0x80000000U), NearestEven)
  inspect(nz.bits.to_uint(), content="32768")
  inspect(nz.inexact, content="false")
}

///|
test "bfloat16: binary32 smallest normal rounds to smallest bfloat16 normal" {
  // 2^-126 is the smallest normal in both formats, so it must be exact.
  let min_normal = Float::reinterpret_from_uint(0x00800000U)
  let conv = of_f32(min_normal, NearestEven)
  inspect(conv.bits.to_uint(), content="128")
  inspect(conv.inexact, content="false")
  inspect(BFloat16::decode(conv.bits).kind.label(), content="normal")
}

///|
/// The two narrowing functions disagree on **signaling** NaNs, and the difference
/// is deliberate — but it was never written down.
///
/// `of_f32` quiets: IEEE 754-2008 §6.2 says an operation on a signaling NaN returns
/// a quiet NaN carrying the payload, and the existing exhaustive test counts exactly
/// 126 widened sNaN patterns as "quieted". `of_f32_truncate` does not quiet: its
/// contract is "keep the top 16 bits, discard the rest", and a NaN whose payload
/// survives in the high half therefore comes back still signaling. Both are NaNs by
/// class, so the difference is only the quiet bit — and until 2026-11-17 `API.md` §3
/// claimed nothing about it either way, which left an asymmetry a reader could only
/// discover by running both. The behaviour stays; the claim is now explicit and
/// pinned (2026-11-17 audit, BN-l).
test "bfloat16: truncation keeps a signaling NaN, rounding quiets it" {
  // Payload in bits 16..21, quiet bit (bit 22) clear: a binary32 signaling NaN.
  let quiet_bit_clear = Float::reinterpret_from_uint(0x7F810000U)
  inspect(quiet_bit_clear.is_nan(), content="true")
  // The widened pattern is read from `to_f32_bits`, not from a `Float`, so this line
  // is a claim about the format rather than about the backend (2026-11-30 BN-p).
  inspect(BFloat16::decode(0x7F81).to_f32_bits(), content="2139160576")
  // The claim below is about the two *narrowings*, so it is made on the bit patterns
  // they are handed. Each narrowing converts the patterns itself rather than reading
  // a `Float`: on js a signaling NaN becomes the JS canonical quiet NaN the moment it
  // is a value, and asserting the value route here would be asserting that instead
  // (`f32_pattern`, and `js_value_route_quiets_nans` at the top of this file).
  //
  // `of_f32_truncate` drops the low half and keeps the quiet bit clear, so `0x7F81`
  // → `0x7F81`. `of_f32` rounds and quiets, so `0x7F81` → `0x7FC1`.
  inspect(of_f32_truncate_pattern(0x7F810000U).to_uint(), content="32641")
  inspect(
    of_f32_pattern(0x7F810000U, NearestEven).bits.to_uint(),
    content="32705",
  )
  // Only bit 6 (bfloat16's quiet bit) separates them, so the payload is untouched
  // and the rounding reports no loss.
  inspect(
    of_f32_truncate_pattern(0x7F810000U).to_uint() | 0x40,
    content="32705",
  )
  inspect(of_f32_pattern(0x7F810000U, NearestEven).inexact, content="false")
  // Both are NaNs by class: the class is not what changes.
  inspect(
    BFloat16::decode(of_f32_truncate_pattern(0x7F810000U)).kind.label(),
    content="nan",
  )
  inspect(
    BFloat16::decode(of_f32_pattern(0x7F810000U, NearestEven).bits).kind.label(),
    content="nan",
  )
  // The negative side: same quieting, sign kept.
  inspect(BFloat16::decode(0xFF81).to_f32_bits(), content="4286644224")
  inspect(of_f32_truncate_pattern(0xFF810000U).to_uint(), content="65409")
  inspect(
    of_f32_pattern(0xFF810000U, NearestEven).bits.to_uint(),
    content="65473",
  )
  // A NaN whose payload is entirely in the discarded low half is the *other* case:
  // there truncation would mint an infinity, so it forces the canonical quiet NaN
  // and the two functions still agree on being quiet.
  let low_payload = Float::reinterpret_from_uint(0x7F800001U)
  inspect(low_payload.is_nan(), content="true")
  inspect(of_f32_truncate(low_payload).to_uint(), content="32704")
  inspect(of_f32_round(low_payload).bits.to_uint(), content="32704")
  inspect(of_f32_round(low_payload).inexact, content="true")
}
