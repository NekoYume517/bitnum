///|
/// A decimal wire pattern as a 128-bit word pair — the internal representation the
/// decimal codec's bit arithmetic runs in.
///
/// Bit 0 is the least significant bit of `lo`; bit 127 the most significant bit of
/// `hi`. Every decimal format is at most 128 bits wide, so one pair holds any
/// pattern, and a 10-bit DPD group, an exponent continuation or a combination field
/// is a shift rather than an allocation.
///
/// **`BigInt` stays the public currency.** `decode_raw` still takes one and
/// `encode_raw` still returns one, `API.md` is unchanged, and no printed or
/// `inexact` rule moves. This is the representation behind those signatures, not a
/// change to them: the previous code spelled the same fields as
/// `big_slice(raw, shift, 10)`, and `big_slice` is three `BigInt` operations
/// (`bit_length`, `>>`, `land`) per field — eleven of them per pattern, measured at
/// 6.7 µs of `decode_raw`'s 7.2 µs on `decimal128` (wasm, 100k patterns).
///
/// The precondition every function here relies on is the format's own width: the
/// caller has already rejected a pattern wider than `bits()`, so nothing above bit
/// `bits() - 1` is set and no shift can leave the pair.
priv struct Wire128 {
  hi : UInt64
  lo : UInt64
}

///|
fn wire_zero() -> Wire128 {
  { hi: 0UL, lo: 0UL, }
}

///|
fn wire_from_u64(v : UInt64) -> Wire128 {
  { hi: 0UL, lo: v, }
}

///|
/// The pair holding `v`'s low 128 bits. `v` is non-negative and already bounded by
/// the caller's width check, so this is a truncation of nothing.
///
/// The `bit_length` test is what keeps decimal32 and decimal64 from paying for a
/// decimal128: `v >> 64` allocates a `BigInt` even when the answer is zero, and two
/// of the three formats never reach bit 64.
fn wire_from_bigint(v : BigInt) -> Wire128 {
  if v.bit_length() <= 64 {
    { hi: 0UL, lo: v.to_uint64(), }
  } else {
    { hi: (v >> 64).to_uint64(), lo: v.to_uint64(), }
  }
}

///|
/// Back to `BigInt`. The low half alone covers decimal32 and decimal64 — a 64-bit
/// pattern is one `UInt64` — so only decimal128 pays for the two-word join.
fn wire_to_bigint(w : Wire128) -> BigInt {
  if w.hi == 0UL {
    BigInt::from_uint64(w.lo)
  } else {
    (BigInt::from_uint64(w.hi) << 64) | BigInt::from_uint64(w.lo)
  }
}

///|
/// Bits `[offset, offset + width)` as a `UInt64`.
///
/// Total in every direction, like `big_slice`: a negative `offset`, a non-positive
/// `width`, or a window that runs past bit 127 reads the empty window (the high
/// zeros), so no caller has to pre-clamp. `width` above 64 is truncated to what the
/// container can answer — the decimal codec only ever asks for 1..12 bits, and the
/// two wide reads (a NaN payload) go through `wire_to_bigint` instead.
///
/// The shift amounts are the point: `offset < 64` in the crossing branch, so
/// `64 - offset` is in `1..63` and `offset >= 64` gives `offset - 64` in `0..63`.
/// Neither can reach the undefined shift by 64.
fn wire_slice(w : Wire128, offset : Int32, width : Int32) -> UInt64 {
  if width <= 0 || offset < 0 || offset >= 128 {
    return 0UL
  }
  let n = if width > 128 - offset { 128 - offset } else { width }
  let raw = if offset >= 64 {
    w.hi >> (offset - 64)
  } else if offset + n <= 64 {
    w.lo >> offset
  } else {
    (w.lo >> offset) | (w.hi << (64 - offset))
  }
  if n >= 64 {
    raw
  } else {
    raw & ((1UL << n) - 1UL)
  }
}

///|
/// The pair shifted left by `n` bits; bits shifted past 127 are dropped, which the
/// width precondition makes unobservable.
fn wire_shl(w : Wire128, n : Int32) -> Wire128 {
  if n <= 0 {
    w
  } else if n >= 128 {
    wire_zero()
  } else if n >= 64 {
    { hi: w.lo << (n - 64), lo: 0UL, }
  } else {
    { hi: (w.hi << n) | (w.lo >> (64 - n)), lo: w.lo << n, }
  }
}

///|
fn wire_or(a : Wire128, b : Wire128) -> Wire128 {
  { hi: a.hi | b.hi, lo: a.lo | b.lo, }
}

///|
/// Bits `[offset, offset + width)` as a pair, for a window wider than the 64 bits
/// `wire_slice` can answer — the NaN payload, which is `bits - 7` bits wide (25, 57
/// and 121 for the three formats).
///
/// Total in the same directions as `wire_slice`: an empty or out-of-range window
/// reads zero rather than shifting by an undefined amount.
fn wire_slice_word(w : Wire128, offset : Int32, width : Int32) -> Wire128 {
  if width <= 0 || offset < 0 || offset >= 128 {
    return wire_zero()
  }
  let n = if width > 128 - offset { 128 - offset } else { width }
  let shifted = wire_shr(w, offset)
  if n >= 128 {
    shifted
  } else if n >= 64 {
    { hi: shifted.hi & ((1UL << (n - 64)) - 1UL), lo: shifted.lo, }
  } else {
    { hi: 0UL, lo: shifted.lo & ((1UL << n) - 1UL), }
  }
}

///|
/// The pair shifted right by `n` bits; bits below bit 0 are dropped. Used to bring
/// a field down to bit 0 — the NaN payload, which is everything below the signaling
/// flag.
fn wire_shr(w : Wire128, n : Int32) -> Wire128 {
  if n <= 0 {
    w
  } else if n >= 128 {
    wire_zero()
  } else if n >= 64 {
    { hi: 0UL, lo: w.hi >> (n - 64), }
  } else {
    { hi: w.hi >> n, lo: (w.lo >> n) | (w.hi << (64 - n)), }
  }
}

///|
/// Read `nhex` hex digits into a pair, most significant first.
///
/// Total: a lone surrogate (`get_char` answers `None`) and a non-hex character are
/// the same fact to a hex reader, so both take the one existing rejection — the
/// same shape `DecimalFormat::from_hex` documents. Both cases are accepted without
/// a `to_upper` copy of the input, which was one whole `String` allocation per call.
fn wire_from_hex(text : String, nhex : Int32) -> Wire128 raise BitnumError {
  let mut hi = 0UL
  let mut lo = 0UL
  for i in 0..<nhex {
    let d = match text.get_char(i) {
      Some(c) =>
        if c >= '0' && c <= '9' {
          c.to_int() - '0'.to_int()
        } else if c >= 'A' && c <= 'F' {
          c.to_int() - 'A'.to_int() + 10
        } else if c >= 'a' && c <= 'f' {
          c.to_int() - 'a'.to_int() + 10
        } else {
          raise UnparsableInput(text, "non-hex character")
        }
      None => raise UnparsableInput(text, "non-hex character")
    }
    hi = (hi << 4) | (lo >> 60)
    lo = (lo << 4) | d.to_uint().to_uint64()
  }
  { hi, lo, }
}
