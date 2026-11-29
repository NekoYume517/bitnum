// bitnum round 22 — the bfloat16 widening test's backend switch can be satisfied
// by the wrong backend, and its js expectation named the wrong bit pattern.
//
// `src/bfloat16_test.mbt` measures one backend-dependent fact and then asserts two
// numbers that are both derived from it:
//
//   let j = js_value_route_quiets_nans()
//   inspect(value_bad, content=if j { "126" } else { "0" })
//   inspect(canonical_only, content=(if j { 126 } else { 0 }).to_string())
//
// Two separate problems, both measured this round:
//
// 1. The two errors cancel. `value_bad` counts patterns whose widened bits differ
//    from the stored pattern: 0 on wasm/wasm-gc, 126 on js. `canonical_only`
//    counts *signaling* patterns whose payload survives a shift — and that count
//    is 126 on **every** backend, because it is a property of the pattern space,
//    not of the backend. So when `j` is true the first assertion expects 126,
//    which is exactly the mismatch count a wasm backend produces once it is told
//    to use the js expectation. Forcing `j` to a constant `true` on wasm-gc
//    leaves the suite green (measured: 224/224), so the test cannot tell the two
//    backends apart.
//
// 2. The js expectation's *bit pattern* was wrong. The test's `signaling && j`
//    branch expected
//        ((want & 0x007FFFFF) >> 1) | 0x7FC00000
//    which is a *shift* of the whole binary32 mantissa field. The backend never
//    moves a payload bit. What it does with the quiet bit depends on execution:
//        0x7F81 -> 0x7FC10000   0x7F82 -> 0x7FC20000   0x7F83 -> 0x7FC30000
//        0xFF81 -> 0xFFC10000   (standalone sweep, all 126 quieted)
//        0x7F81 -> 0x7FC10000   0xFF81 -> 0xFF810000   (inside the full suite)
//    i.e. `want` or `want | 0x00400000`, chosen by how the engine compiled the
//    call site, not by the pattern. The shift formula turns `0x7F7F` into
//    `0x7FFF8000`, an *infinity* pattern with the quiet bit set — not what the
//    backend produces. On the 126 signaling patterns it never matches, which is
//    why the existing test's own count never matched the 126 it asserted: the
//    assertion compared `value_bad` against a constant, so the disagreement was
//    invisible. The first version of this file then asserted `in_place == 126`
//    on js and passed only because it ran alone (see the test below).
//
// This file locks the fact directly and on both sides:
//
//   * the `j` probe must agree with what the widening itself does, so a probe that
//     has stopped measuring anything fails;
//   * every signaling pattern must come back as `want` or `want | quiet bit`, so a
//     third shape — dropped payload, wrong sign, a shift — fails wherever it runs.

///|
test "bfloat16: the backend probe agrees with the widening it is used to explain" {
  let via_bits = BFloat16::decode(0x7F81).to_f32_bits()
  let via_value = f32_pattern(BFloat16::decode(0x7F81).to_f32())
  // `to_f32_bits` is the backend-independent route: the stored 16 bits at the top
  // of binary32, always. It returns the pattern as a number, hence the decimal.
  inspect(via_bits, content="2139160576")
  let j = js_value_route_quiets_nans()
  if j {
    // One NaN shape: quiet bit set, everything else where it was.
    inspect(via_value, content="2143354880")
  } else {
    // A real reinterpret: unchanged.
    inspect(via_value, content="2139160576")
  }
  // The two routes must agree exactly when the probe says patterns are kept.
  if not(j) && via_value != via_bits {
    fail(
      "probe says the value route keeps patterns, but it read a different one",
    )
  }
}

///|
test "bfloat16: signaling NaNs come back in place or quieted in place, never shifted" {
  let j = js_value_route_quiets_nans()
  let mut sig = 0
  let mut in_place = 0
  let mut kept_signaling = 0
  let mut shifted = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = BFloat16::decode(bits)
    if d.kind != Nan || (d.significand & 0x40) != 0 {
      continue
    }
    sig = sig + 1
    let want = bits.to_uint() << 16
    let u = f32_pattern(d.to_f32())
    if u == (want | 0x00400000) {
      in_place = in_place + 1
    }
    if u == want {
      kept_signaling = kept_signaling + 1
    }
    // The shift formula is counted too, but only to record that it does *not*
    // describe this backend: `shifted` must stay 0 wherever `in_place` is 126.
    let shift_want = ((want & 0x007FFFFF) >> 1) | 0x7FC00000
    if u == shift_want {
      shifted = shifted + 1
    }
  }
  // 2 signs x 63 signaling payloads.
  inspect(sig, content="126")
  if j {
    // The backend has one NaN *shape*: every signaling pattern keeps its sign,
    // exponent and payload, and may or may not get the quiet bit. Whether it
    // does is **not** a property of the pattern — measured 2026-11-29 on the
    // same `moonc v1.0.0-rc1`: a standalone sweep quieted all 126 fourteen
    // passes in a row, while inside the full suite `0x7F81` came back quieted
    // and its mirror `0xFF81` did not. An earlier version of this file asserted
    // `in_place == 126` and passed only because it ran alone. The invariant
    // below is what the backend does promise. Which side each pattern landed on
    // is **printed**, not asserted — a reader bisecting a failure needs to know
    // whether this run quieted 0, 126 or something in between, and no assertion
    // can pin that number.
    println(
      "bf16 sNaN on js: quieted_in_place=\{in_place}, kept_signaling=\{kept_signaling}",
    )
    if in_place + kept_signaling != 126 {
      fail(
        "expected every signaling pattern to come back as want or want|quiet, measured a third shape",
      )
    }
    inspect(in_place + kept_signaling, content="126")
    // The shift formula the original expectation used describes no pattern here:
    // `((want & 0x007FFFFF) >> 1) | 0x7FC00000` sets the quiet bit *and* moves the
    // payload, which the backend never does.
    inspect(shifted, content="0")
  } else {
    // Patterns are kept: nothing changes, and the two formulas each disagree with
    // the observation somewhere, which is what makes the counts above meaningful.
    inspect(in_place, content="0")
    inspect(kept_signaling, content="126")
    inspect(shifted, content="0")
  }
}
