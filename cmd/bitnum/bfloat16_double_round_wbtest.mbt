///|
/// BN-43-1 (2026-12-03 audit, P2): `bits bfloat16` round-adjusted a literal
/// **twice** and returned a value one ulp above the correctly rounded one.
///
/// bfloat16 is the high half of binary32, so `bfloat16_convert` narrowed through
/// `Float::from_double(x)` and then asked `of_f32` for the bf16 pattern. That is
/// two roundings of the user's number: binary64 -> binary32 -> bfloat16. The
/// first one is invisible whenever the second is asked about a tie, and it can
/// *create* a tie that the literal did not sit on:
///
///   the literal 0.12646484374999997 is strictly below the bf16 midpoint
///   0.12646484375 = 129.5 x 2^-10, so nearest-even must answer 0x3E01
///   (129 x 2^-10). binary32 cannot represent the literal — its ulp there is
///   2^-27, far coarser than the distance to the midpoint — so the first
///   narrowing lands exactly on 129.5 x 2^-10, and the second rounding then sees
///   a tie and goes to even, which is 0x3E02.
///
/// The `inexact` note cannot catch it: the two-step answer is also inexact, so
/// the tool printed `rounded (inexact)` and a value nobody asked for. Measured
/// over every bf16 midpoint (for each one, the binary64 immediately below it, so
/// the first narrowing lands on the tie): 16319 of 32639 are one ulp high — the
/// half where ties-to-even rounds up. The binary16 path has no such split (a
/// binary64 is more than enough to hold every binary16 boundary), which is why
/// this is bfloat16's own defect.
///
/// What the docs promise is one rounding of the literal: `bits_report` says "the
/// input is a decimal number converted in the format's own rounding (nearest,
/// ties to even)".
test "bits: bfloat16 rounds the literal once, not through binary32" {
  // strictly below the midpoint -> down
  match bits_report("bfloat16", "0.12646484374999997") {
    report => {
      inspect(report.out[0], content="3E01")
      inspect(report.code, content="0")
    }
  }
  // the same band at a large exponent and at a small one
  inspect(
    bits_report("bfloat16", "1.4930333484658665e+20").out[0],
    content="6101",
  )
  inspect(
    bits_report("bfloat16", "1.1959855328314004e-10").out[0],
    content="2F03",
  )
  // the sign is not a factor
  inspect(
    bits_report("bfloat16", "-0.12646484374999997").out[0],
    content="BE01",
  )
}

///|
/// The other half of the same rule: the midpoint itself **is** a tie, and ties go
/// to even. This is what the two-step narrowing used to answer for the value just
/// below it, so the pair pins both directions and shows the fix is not "always
/// round down".
test "bits: bfloat16 tie goes to even, exactly at the midpoint" {
  inspect(bits_report("bfloat16", "0.12646484375").out[0], content="3E02")
  inspect(bits_report("bfloat16", "-0.12646484375").out[0], content="BE02")
}
