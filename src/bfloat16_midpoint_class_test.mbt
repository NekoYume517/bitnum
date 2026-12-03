///|
/// BN-43-1 as a **class**, not four hand-picked examples.
///
/// The defect: `bits bfloat16` narrowed the literal binary64 -> binary32 ->
/// bfloat16, two roundings of the user's number. The first is invisible whenever
/// the second is asked about a tie, and it can *create* a tie the literal never sat
/// on — so half the midpoints came back one ulp high.
///
/// `bfloat16_double_round_wbtest.mbt` pins three literals and a sign. That proves
/// the three literals; it does not prove the conversion. This file proves the
/// conversion, over the whole family:
///
///   **for every one of the 32,639 bf16 midpoints, the binary64 immediately below
///   and the binary64 immediately above both round to the correct side.**
///
/// The family is exactly the adjacent-pattern gaps of the finite non-negative
/// range: patterns `0 .. 0x7F7E` each have a finite successor, which is 32,639
/// pairs. Every midpoint is `(a + b) / 2` and is representable in binary64 (bf16
/// needs 9 significand bits, binary64 has 53), so the two neighbours one binary64
/// ulp away are the tightest possible witnesses: neither is a tie, and both are
/// closer to their own side than to the other.
///
/// The oracle is not another implementation. It is the definition: for a value
/// strictly between two adjacent representable numbers, nearest-rounding must
/// answer the nearer one, and each directed mode must answer the one in its
/// direction. That is IEEE 754-2008 §4.3, transcribed.

///|
/// The binary64 immediately above `x`, by bit pattern. `x` is finite and positive.
fn bf64_next_up(x : Double) -> Double {
  (x.reinterpret_as_uint64() + 1UL).reinterpret_as_double()
}

///|
/// The binary64 immediately below `x`, by bit pattern. `x` is finite and positive.
fn bf64_next_down(x : Double) -> Double {
  (x.reinterpret_as_uint64() - 1UL).reinterpret_as_double()
}

///|
/// Which side of the midpoint `x` sits on, given the lower neighbour's pattern
/// `lo`. Answers the five modes' expected pattern.
///
/// `positive` selects the mirror: for a negative value the magnitude's lower
/// neighbour is the *larger* magnitude, so "toward zero" is the lower pattern and
/// "toward positive" is the higher one — the two directions swap, which is the
/// half of this rule that a sign-blind test cannot see.
fn expected_bf16(
  lo : Int32,
  positive : Bool,
  above_mid : Bool,
  mode : RoundingMode,
) -> Int32 {
  let hi = lo + 1
  // The magnitude decides `nearest` and `toward_zero`, and neither depends on the
  // sign: `lo` is always the *smaller* magnitude of the pair, so a value below the
  // midpoint is nearer `lo` whichever side of zero it is on, and "toward zero" is
  // always the smaller magnitude. Getting this wrong the other way — mirroring
  // `toward_zero` with the sign — is what the first draft of this oracle did, and
  // the sweep caught it on exactly the two negative probes of every gap.
  let nearest = if above_mid { hi } else { lo }
  let magnitude = match mode {
    NearestEven => nearest
    NearestAway => nearest
    TowardZero => lo
    // The two directed modes are the only ones the sign moves, and it swaps them.
    TowardPositive => if positive { hi } else { lo }
    TowardNegative => if positive { lo } else { hi }
  }
  if positive {
    magnitude
  } else {
    0x8000 + magnitude
  }
}

///|
test "BN-43-1 class: every bf16 midpoint, both binary64 neighbours, five modes" {
  let modes : Array[RoundingMode] = [
    NearestEven,
    NearestAway,
    TowardZero,
    TowardPositive,
    TowardNegative,
  ]
  let mut checked = 0
  let mut bad = 0
  let log : Array[String] = []
  // `p` runs over every finite non-negative pattern whose successor is finite.
  // 0x7F7F is the largest finite bfloat16; 0x7F80 is infinity, so the gap above
  // 0x7F7F is an overflow band, not a midpoint, and is covered separately below.
  for p in 0..<0x7F7F {
    let a = BFloat16::decode(p.to_uint16()).to_f64()
    let b = BFloat16::decode((p + 1).to_uint16()).to_f64()
    let mid = (a + b) / 2.0
    // The precondition the whole family rests on: the midpoint is exact in
    // binary64, so "one ulp away" is a real distance and not a rounding artifact.
    if mid != a / 2.0 + b / 2.0 {
      bad = bad + 1
      if log.length() < 8 {
        log.push("midpoint not exact at p=\{p}")
      }
      continue
    }
    let below = bf64_next_down(mid)
    let above = bf64_next_up(mid)
    // Strictly below the midpoint: nearest answers the lower neighbour, and every
    // directed mode answers the neighbour in its own direction.
    for mi in 0..<5 {
      checked = checked + 1
      let got = bfloat16_of_f64(below, modes[mi]).bits.to_int()
      let want = expected_bf16(p, true, false, modes[mi])
      if got != want {
        bad = bad + 1
        if log.length() < 8 {
          log.push("below p=\{p} mi=\{mi} got=\{got} want=\{want}")
        }
      }
      // Strictly above: the mirror.
      checked = checked + 1
      let got2 = bfloat16_of_f64(above, modes[mi]).bits.to_int()
      let want2 = expected_bf16(p, true, true, modes[mi])
      if got2 != want2 {
        bad = bad + 1
        if log.length() < 8 {
          log.push("above p=\{p} mi=\{mi} got=\{got2} want=\{want2}")
        }
      }
      // The same two points negated: the sign must only move the pattern, never
      // the magnitude decision. This is the "classification is stable under sign"
      // half, and it is what the old two-step route broke unevenly (16319 of
      // 32639 midpoints, i.e. exactly the ties-to-even-up half).
      checked = checked + 1
      let got3 = bfloat16_of_f64(-below, modes[mi]).bits.to_int()
      let want3 = expected_bf16(p, false, false, modes[mi])
      if got3 != want3 {
        bad = bad + 1
        if log.length() < 8 {
          log.push("neg-below p=\{p} mi=\{mi} got=\{got3} want=\{want3}")
        }
      }
      checked = checked + 1
      let got4 = bfloat16_of_f64(-above, modes[mi]).bits.to_int()
      let want4 = expected_bf16(p, false, true, modes[mi])
      if got4 != want4 {
        bad = bad + 1
        if log.length() < 8 {
          log.push("neg-above p=\{p} mi=\{mi} got=\{got4} want=\{want4}")
        }
      }
    }
  }
  // 32639 gaps x 5 modes x 4 probes (below/above, both signs).
  inspect(checked, content="652780")
  for line in log {
    println(line)
  }
  inspect(bad, content="0")
}

///|
test "BN-43-1 class: the gap above the largest finite bf16 is specified, all modes" {
  // The one gap the sweep above excludes. It is not policy: IEEE 754-2008 §7.4
  // says nearest modes overflow to infinity and the directed modes do not unless
  // the direction points away from zero. `overflow_to_infinity` is the shared rule,
  // so this asserts the bfloat16 route actually reaches it.
  let modes : Array[RoundingMode] = [
    NearestEven,
    NearestAway,
    TowardZero,
    TowardPositive,
    TowardNegative,
  ]
  let largest = BFloat16::decode(0x7F7F).to_f64()
  let mid = (largest + pow2_exact(128)) / 2.0
  let pos : Array[Int32] = [0x7F80, 0x7F80, 0x7F7F, 0x7F80, 0x7F7F]
  let neg : Array[Int32] = [0xFF80, 0xFF80, 0xFF7F, 0xFF7F, 0xFF80]
  for mi in 0..<5 {
    let c = bfloat16_of_f64(mid, modes[mi])
    inspect(c.bits.to_int(), content=pos[mi].to_string())
    inspect(c.inexact, content="true")
    let n = bfloat16_of_f64(-mid, modes[mi])
    inspect(n.bits.to_int(), content=neg[mi].to_string())
    inspect(n.inexact, content="true")
  }
}

///|
test "BN-43-1 class: every bf16 pattern is a fixed point of the conversion" {
  // The other half of "one rounding": when the value is already representable the
  // answer must be the value itself, on every one of the 65,536 patterns. A
  // two-step route can still satisfy this — which is exactly why it never caught
  // BN-43-1 — so it is a necessary condition, not a sufficient one. Both are here.
  let mut bad = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = BFloat16::decode(bits)
    if d.kind == Nan {
      continue
    }
    let back = bfloat16_of_f64(d.to_f64(), NearestEven).bits
    if back != bits {
      bad = bad + 1
    }
  }
  inspect(bad, content="0")
}
