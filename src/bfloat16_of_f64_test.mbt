///|
/// `bfloat16_of_f64` is the one-step binary64 → bfloat16 rounding the CLI needs
/// (BN-43-1). Two things have to hold, and both are checkable exhaustively here
/// because the target domain is 65536 patterns:
///
///   - every bfloat16 pattern widens to its exact binary64 and comes back
///     unchanged — the conversion is the identity on the format, which is what
///     "round to nearest" means when the value is already representable
///   - a signaling NaN comes back with its quiet bit set and its payload intact,
///     the rule `of_f32_pattern` already states
///
/// The two values that used to come back one ulp high are pinned beside the sweep,
/// so the regression cannot return quietly: 0.12646484374999997 is *strictly*
/// below the midpoint 129.5 x 2^-10, and 1.4930333484658665e+20 is below the
/// midpoint at a large exponent where binary32 is far coarser than binary64.
test "bfloat16_of_f64: exhaustive identity over the format, and the tie band" {
  let mut wrong = 0
  for i = 0; i < 65536; i = i + 1 {
    let bits = (i.to_uint() & 0xFFFF).to_uint16()
    let d = BFloat16::decode(bits)
    let back = bfloat16_of_f64(d.to_f64(), NearestEven).bits
    let want = if d.kind == Nan && not((d.significand & 0x40) != 0) {
      // A signaling NaN is quieted by definition; nothing else may move.
      (bits.to_uint() | 0x40).to_uint16()
    } else {
      bits
    }
    if back != want {
      wrong = wrong + 1
    }
  }
  inspect(wrong, content="0")
  // The band: strictly below a midpoint rounds down, and the midpoint itself is a
  // tie that goes to even. This pair is what the two-step narrowing got wrong.
  inspect(
    bfloat16_of_f64(0.12646484374999997, NearestEven).bits.to_uint(),
    content="15873",
  )
  inspect(
    bfloat16_of_f64(0.12646484375, NearestEven).bits.to_uint(),
    content="15874",
  )
  inspect(
    bfloat16_of_f64(1.4930333484658665e+20, NearestEven).bits.to_uint(),
    content="24833",
  )
  // Both ends of the exponent range, where the subnormal quantum (2^-133) and the
  // overflow threshold (2^128) live.
  inspect(
    bfloat16_of_f64(pow2_exact(-133), NearestEven).bits.to_uint(),
    content="1",
  )
  inspect(
    bfloat16_of_f64(pow2_exact(-134), NearestEven).bits.to_uint(),
    content="0",
  )
  inspect(
    bfloat16_of_f64(pow2_exact(128), NearestEven).bits.to_uint(),
    content="32640",
  )
  inspect(
    bfloat16_of_f64(3.3895313892515355e38, NearestEven).bits.to_uint(),
    content="32639",
  )
}
