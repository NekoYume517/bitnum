// bitnum round 22 — the backend table's "invisible payload" row names a finite
// number as a signaling NaN.
//
// `README.md` §后端无关 and `API.md` both carry this row:
//
//   | signaling NaN `0x7F7F` / `0x7FFF`（payload 在 bit 16 不可见） | 原样 | 落到规范 quiet NaN |
//
// bfloat16 is `s(1) e(8) m(7)`. `0x7F7F` has exponent `0xFE`, so it is the
// **largest finite** bfloat16 (3.3895313892515355e+38) — the value
// `bitnum table bfloat16` prints as `max finite`, and the value `src/bfloat16.mbt`
// builds when it needs max-finite. It is not a NaN at all. The signaling NaN whose
// payload bit sits where binary32 cannot see it is `0x7FBF`; `0x7FFF` is the quiet
// NaN with the same property.
//
// Measured on `moonc v1.0.0-rc1` this round:
//
//   0x7F7F  normal   0x7F7F0000 on every backend (nothing happens at all)
//   0x7FBF  sNaN     js: 0x7FFF0000 — a *quiet NaN*, the widening sets the quiet
//                    bit and leaves the zero payload where it was
//                    wasm/wasm-gc: unchanged
//   0x7FFF  qNaN     js: 0x7FFF0000 (unchanged)                 wasm/wasm-gc: unchanged
//
// so the row's first member is wrong in kind, and its "落到规范 quiet NaN" gloss
// is right for neither of the two patterns it names on js: `0x7FBF` lands on a
// quiet NaN (this header used to call that pattern an **infinity** — the infinity
// is `0x7F800000`, one quiet bit away from the NaN it was mistaken for, BN-31),
// `0x7FFF` does not move.
//
// This file locks the classification from the geometry, so a document that calls a
// finite value a NaN fails, and a line — in a document or in this file's own
// header — that calls the widened NaN an infinity fails too.

///|
/// `true` when the 16-bit pattern has the all-ones exponent, i.e. is Inf or NaN.
fn has_all_ones_exponent(bits : UInt32) -> Bool {
  ((bits >> 7) & 0xFF) == 0xFF
}

///|
test "bfloat16: the backend table's 'invisible payload' patterns are NaNs" {
  // Geometry, read off the pattern rather than trusted from the table.
  inspect(has_all_ones_exponent(0x7F7F), content="false")
  inspect(has_all_ones_exponent(0x7FBF), content="true")
  inspect(has_all_ones_exponent(0x7FFF), content="true")
  // And the decoder agrees with the geometry.
  inspect(BFloat16::decode(0x7F7F).kind == Normal, content="true")
  inspect(BFloat16::decode(0x7FBF).kind == Nan, content="true")
  inspect(BFloat16::decode(0x7FFF).kind == Nan, content="true")
  // 0x7F7F is the max finite value — that is what makes calling it a NaN wrong.
  inspect(
    BFloat16::decode(0x7F7F).to_f64() > BFloat16::decode(0x7F7E).to_f64(),
    content="true",
  )
}

///|
test "docs: no document calls the finite pattern 0x7F7F a NaN" {
  // The two files that carried the row. A correct rewrite may still mention both
  // patterns — the point is that the *row* must not label the pair as signaling
  // NaNs, and must not attach the "invisible payload" gloss to a finite number.
  let files : Array[String] = ["README.md", "API.md", "docs/DEMO.md"]
  let mut offenders = 0
  for name in files {
    let text = @fs.read_file_to_string(name)
    for line in text.split("\n") {
      let l = line.to_owned()
      // The offending shape: one line that mentions 0x7F7F *and* calls it a NaN.
      if l.contains("0x7F7F") &&
        (l.contains("NaN") || l.contains("nan")) &&
        not(l.contains("max finite")) &&
        not(l.contains("最大有限值")) {
        // A line that *retracts* the mistake ("0x7F7F is not a NaN") is fine; the
        // offense is presenting it as one.
        if l.contains("不是") && l.contains("NaN") {
          continue
        }
        // `$ bitnum value decimal32 7F7FFFFF` and other decimal32 hex strings are
        // a different number that merely starts the same way.
        if l.contains("7F7FFFFF") || l.contains("7F7F FFFF") {
          continue
        }
        offenders = offenders + 1
        println("\{name}: \{l}")
      }
    }
  }
  inspect(offenders, content="0")
}

///|
/// Understands a binary32 pattern by its fields (IEEE 754-2008 §3.6): an all-ones
/// exponent with a zero fraction is Infinity, with a non-zero fraction is a NaN.
///
/// Written here from the geometry, so the judgement on a *widened* pattern does
/// not rest on the same code that produced it.
fn binary32_class(u : UInt32) -> FloatClass {
  let exponent = (u >> 23) & 0xFF
  let fraction = u & 0x7FFFFF
  if exponent == 0xFF {
    if fraction == 0 {
      Infinity
    } else {
      Nan
    }
  } else if exponent == 0 {
    if fraction == 0 {
      Zero
    } else {
      Subnormal
    }
  } else {
    Normal
  }
}

///|
/// BN-31: the band with the all-ones exponent holds exactly one Infinity per sign,
/// and the widened pattern the backend table quotes — `0x7FFF0000` — is not it.
///
/// bfloat16 is the high half of a binary32, so widening is a left shift by 16 and
/// the split survives it: `0x7F80` is +Infinity, and all 127 patterns above it are
/// NaNs because their fractions are non-zero. The infinity's pattern is
/// `0x7F800000`; `0x7FFF0000` differs from it in the **fraction**, which is what
/// makes the datum a NaN. README.md called it "即**无穷**模式", and so did the
/// header of this file: the whole band is walked here so the two cannot drift back.
test "binary32: 0x7FFF0000 is a NaN and the band's only Infinity is 0x7F800000" {
  // The patterns that name the mistake, judged from their fields.
  inspect(binary32_class(0x7F800000) == Infinity, content="true")
  inspect(binary32_class(0x7FFF0000) == Nan, content="true")
  // The widened sNaN that started it: quieting moves the quiet bit, not the
  // class.
  inspect(binary32_class(0x7FBF0000) == Nan, content="true")
  // The band, both signs, one pattern at a time.
  let wrong : Array[Int32] = []
  for low in [0x7F80, 0xFF80] {
    for bits in low..<=(low + 0x7F) {
      let widened = BFloat16::decode(bits.to_uint16()).to_f32_bits()
      let want : FloatClass = if bits == low { Infinity } else { Nan }
      if binary32_class(widened) != want {
        wrong.push(bits)
      }
    }
  }
  let first = if wrong.length() > 0 { wrong[0] } else { -1 }
  inspect(first, content="-1")
  inspect(wrong.length(), content="0")
  // The 16-bit and 32-bit spellings of the same pattern, so a row that quotes one
  // while meaning the other is caught: bfloat16 `0x7FFF` is a NaN, and its
  // widening is exactly `0x7FFF0000`.
  inspect(BFloat16::decode(0x7FFF).kind == Nan, content="true")
  inspect(BFloat16::decode(0x7FFF).to_f32_bits() == 0x7FFF0000, content="true")
}

///|
/// BN-31: `0x7FFF0000` is a quiet NaN, not the infinity — that is `0x7F800000`,
/// and one quiet bit apart is the whole difference.
///
/// The class is a property of the pattern, so the lock is on the line that names
/// it: a line that names the pattern and also names an infinity must name
/// `0x7F800000` as well — then it is explaining the difference instead of
/// repeating the mistake. This file's own header is scanned too: it used to claim
/// that "a test comment that repeats the mistake fails" while nothing scanned
/// comments, and the header did repeat it.
test "docs: nothing calls 0x7FFF0000 an infinity; the infinity is 0x7F800000" {
  let files : Array[String] = [
    "README.md", "API.md", "docs/DEMO.md", "src/backend_table_pattern_test.mbt",
  ]
  let mut named = 0
  let mut offenders = 0
  for name in files {
    let text = @fs.read_file_to_string(name) catch { _ => "" }
    for line in text.split("\n") {
      let l = line.to_owned()
      if l.contains("0x7FFF0000") {
        named = named + 1
        // The offense is calling *that pattern* an infinity. A line that names the
        // real infinity (`0x7F800000`) next to it is explaining the difference,
        // which is the opposite of the mistake; so is one that retracts it.
        let calls_infinity = l.contains("无穷") ||
          l.contains("infinity") ||
          l.contains("Infinity")
        if calls_infinity &&
          not(l.contains("0x7F800000")) &&
          not(l.contains("不是")) {
          offenders = offenders + 1
          println("\{name}: \{l}")
        }
      }
    }
  }
  // Named somewhere — otherwise this test would pass by reading nothing, which is
  // the failure it exists to catch.
  inspect(named > 0, content="true")
  inspect(offenders, content="0")
}
