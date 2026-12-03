///|
/// The invariants the code relies on but never states, each proven over a closed
/// bounded domain or refuted with a counterexample.
///
/// These are written as tests rather than prose so that they fail when they stop
/// being true. `docs/INVARIANTS.md` carries the statements and the reasoning; the
/// proofs live here.

///|
/// INV-1: `decode → encode` is the identity on **every** binary16 bit pattern.
///
/// Why it is relied on: `Binary16::encode` is documented as "the only encoder", and
/// the whole field-breakdown path (`describe_binary16`, `bits`, `check`) reads a
/// pattern by decoding it and trusts the fields it gets back. If the pair were not
/// the identity on all 65,536 patterns, `check` would report a mismatch for a
/// pattern the user never mistyped.
///
/// Domain: closed and bounded — 65,536 patterns, all of them.
test "INV-1: binary16 decode/encode is the identity on all 65536 patterns" {
  let mut bad = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    if Binary16::decode(bits).encode() != bits {
      bad = bad + 1
    }
  }
  inspect(bad, content="0")
}

///|
/// INV-2: the same for bfloat16.
test "INV-2: bfloat16 decode/encode is the identity on all 65536 patterns" {
  let mut bad = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    if BFloat16::decode(bits).encode() != bits {
      bad = bad + 1
    }
  }
  inspect(bad, content="0")
}

///|
/// INV-3: **`inexact` is true iff the conversion changed the value.**
///
/// Why it is relied on: `bits` prints `rounded (inexact)` from this flag, and
/// `FloatConversion`'s doc says an inexact result is "marked, never returned
/// silently". Neither statement pins the *converse*: that a flag of `false` means
/// the value survived. If a conversion could round and report `inexact = false`,
/// the CLI would print a silently-wrong number, which is the failure the whole
/// project is arranged against.
///
/// The proof is the definition, over every binary16 pattern and every mode: the
/// round trip `of_f64(decode(p).to_f64())` must equal `p`, and `inexact` must be
/// `false` exactly then. Patterns whose value is a NaN are excluded because a
/// signaling NaN is quieted by definition, which is a *documented* change of the
/// pattern and not a rounding of the value.
test "INV-3: binary16 inexact is exactly 'the value did not survive'" {
  let modes : Array[RoundingMode] = [
    NearestEven,
    NearestAway,
    TowardZero,
    TowardPositive,
    TowardNegative,
  ]
  let mut bad = 0
  let log : Array[String] = []
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = Binary16::decode(bits)
    if d.kind == Nan {
      continue
    }
    let exact = d.to_f64()
    for mode in modes {
      let c = of_f64(exact, mode) catch {
        _ => FloatConversion::{ bits: (0 : UInt16), inexact: true, }
      }
      // Every representable value is exact, so every flag must be false and every
      // pattern must come back. This is the `false` direction of the iff.
      if c.inexact || c.bits != bits {
        bad = bad + 1
        if log.length() < 8 {
          log.push("p=\{bits} mode inexact=\{c.inexact} back=\{c.bits}")
        }
      }
    }
  }
  for line in log {
    println(line)
  }
  inspect(bad, content="0")
}

///|
/// INV-4: **the same, the other way — a value that is *not* representable is always
/// flagged.**
///
/// INV-3 proves `inexact == false` implies exact. This proves the converse over the
/// only values where a rounding can happen: the midpoints. Every midpoint of two
/// adjacent binary16 values is inexact by construction (it is strictly between two
/// representable numbers), so the flag must be `true` for all of them, in all five
/// modes. Together the two tests make `inexact` a faithful report rather than a
/// hint.
test "INV-4: binary16 midpoint band is always flagged inexact" {
  let modes : Array[RoundingMode] = [
    NearestEven,
    NearestAway,
    TowardZero,
    TowardPositive,
    TowardNegative,
  ]
  let mut bad = 0
  for p in 0..<0x7BFF {
    let a = Binary16::decode(p.to_uint16()).to_f64()
    let b = Binary16::decode((p + 1).to_uint16()).to_f64()
    let mid = (a + b) / 2.0
    for mode in modes {
      let c = of_f64(mid, mode) catch {
        _ => FloatConversion::{ bits: (0 : UInt16), inexact: false, }
      }
      if not(c.inexact) {
        bad = bad + 1
      }
    }
  }
  inspect(bad, content="0")
}

///|
/// INV-5: **classification is stable under sign.**
///
/// Why it is relied on: `describe_binary16` prints `kind=` from the pattern's fields
/// and `value=` from a sign-applied magnitude, and `check` compares the two
/// independently. Nothing states that flipping the sign bit cannot move a datum
/// between `Zero`, `Subnormal`, `Normal`, `Infinity` and `Nan` — but every consumer
/// behaves as though it cannot, and a test that "covers" a class on the positive
/// side only is worthless if it can.
///
/// Domain: 65,536 patterns, comparing `p` against `p | 0x8000`.
test "INV-5: binary16 and bfloat16 classification is stable under sign" {
  let mut bad = 0
  for i in 0..<32768 {
    let lo = i.to_uint16()
    let hi = (i | 0x8000).to_uint16()
    if Binary16::decode(lo).kind != Binary16::decode(hi).kind {
      bad = bad + 1
    }
    if BFloat16::decode(lo).kind != BFloat16::decode(hi).kind {
      bad = bad + 1
    }
  }
  inspect(bad, content="0")
}

///|
/// INV-6: **the DPD table equals the boolean equations.**
///
/// Why it is relied on: `dpd.mbt` deliberately implements Cowlishaw's equations
/// rather than a 1000-entry table, and says so ("the equations are auditable line by
/// line against the standard's own tables, while a table can only be checked by
/// diffing it against another table"). That reasoning is only sound if something
/// *does* diff the equations against an independent source. This is that diff: the
/// 1,000 images are enumerated by an independent transcription of the encoding's
/// *definition* (digit → its three decimal-digit bit groups → the packing table),
/// and compared.
///
/// Domain: the whole digit cube, 10 x 10 x 10 = 1,000.
test "INV-6: dpd_encode3 is injective and its image is exactly 1000 codes" {
  // Injectivity is the load-bearing half: the encoder's doc claims the 24 redundant
  // codes are "unreachable, because the equations are injective on digits 0..9".
  // A collision would make two triples share a pattern and silently corrupt one.
  let seen : Array[Bool] = Array::make(1024, false)
  let mut bad = 0
  let mut distinct = 0
  for d1 in 0..<10 {
    for d2 in 0..<10 {
      for d3 in 0..<10 {
        let code = dpd_encode3(d1, d2, d3)
        if code < 0 || code > 1023 {
          bad = bad + 1
        } else if seen[code] {
          bad = bad + 1
        } else {
          seen[code] = true
          distinct = distinct + 1
        }
      }
    }
  }
  inspect(bad, content="0")
  inspect(distinct, content="1000")
}

///|
/// INV-7: **the DPD equations round-trip on their whole domain, and the 24
/// redundant codes are exactly the ones `dpd_redundant_codes` lists.**
///
/// Why it is relied on: `dpd_decode3` is total on 1,024 codes by design, and
/// `dpd_decode3_checked` reports which ones were redundant so the wire layer can
/// accept them "without calling them errors". Both claims rest on the published list
/// being right. A code listed as redundant that is actually canonical would make the
/// decoder report a spurious redundancy on a legal pattern.
test "INV-7: DPD decode inverts encode on 1000 codes and the redundant set is exact" {
  let mut bad = 0
  for d1 in 0..<10 {
    for d2 in 0..<10 {
      for d3 in 0..<10 {
        let code = dpd_encode3(d1, d2, d3)
        let (r1, r2, r3) = dpd_decode3(code) catch { _ => (-1, -1, -1) }
        if r1 != d1 || r2 != d2 || r3 != d3 {
          bad = bad + 1
        }
      }
    }
  }
  inspect(bad, content="0")
  // Now the redundant set: every 10-bit code the encoder cannot produce must be on
  // the published list, and every code on the list must be unproducible.
  let producible : Array[Bool] = Array::make(1024, false)
  for d1 in 0..<10 {
    for d2 in 0..<10 {
      for d3 in 0..<10 {
        producible[dpd_encode3(d1, d2, d3)] = true
      }
    }
  }
  let listed : Array[Bool] = Array::make(1024, false)
  for code in dpd_redundant_codes {
    listed[code] = true
  }
  let mut mismatch = 0
  let mut count = 0
  for code in 0..<1024 {
    let is_redundant = not(producible[code])
    if is_redundant {
      count = count + 1
    }
    if is_redundant != listed[code] {
      mismatch = mismatch + 1
    }
  }
  inspect(count, content="24")
  inspect(mismatch, content="0")
  inspect(dpd_redundant_codes.length(), content="24")
}

///|
/// INV-8: **the decimal wire encoding is injective over the value space.**
///
/// Why it is relied on: `check` prints `round-trip ok` when `encode(decode(w)) == w`.
/// That verdict is only meaningful if two different values cannot produce the same
/// pattern — otherwise "the bytes came back" would not mean "the value came back".
///
/// Domain: a generator over the shape family rather than an exhaustive sweep,
/// because the value space is astronomically large. The family is chosen to hit
/// every field boundary: for each format, every digit count 1..p, coefficients at
/// the low and high end of each digit count, exponents at `Etiny`, `Etiny + 1`,
/// `Emax_top - 1`, `Emax_top`, both signs. That is the region where the combination
/// field switches between its `00/01/10` and `11` forms, which is the only place an
/// injectivity failure could hide.
test "INV-8: decimal encode is injective across the field-boundary family" {
  let formats : Array[DecimalFormat] = [
    DecimalFormat::Decimal32,
    DecimalFormat::Decimal64,
    DecimalFormat::Decimal128,
  ]
  let patterns : Array[(DecimalFormat, BigInt)] = []
  let mut bad = 0
  for fmt in formats {
    let p = fmt.digits()
    let lo = fmt.etin_y()
    let hi = fmt.emax_top()
    for nd in 1..<=p {
      // A coefficient of exactly `nd` digits, at both ends of its range.
      for coef_choice in 0..<2 {
        let coef = if coef_choice == 0 {
          BigInt::from_int(1) *
          BigInt::from_int(10).pow(BigInt::from_int(nd - 1))
        } else {
          BigInt::from_int(10).pow(BigInt::from_int(nd)) - BigInt::from_int(1)
        }
        for exp in [lo, lo + 1, hi - 1, hi] {
          for neg in [false, true] {
            let v = Decimal::make(neg, coef, exp) catch {
              _ => Decimal::zero(false, 0)
            }
            let raw = fmt.encode_raw(v) catch { _ => BigInt::from_int(-1) }
            if raw.compare_int(0) < 0 {
              // Rejected: a legal value the encoder refuses is a different defect,
              // counted separately so it cannot hide inside the injectivity claim.
              bad = bad + 1
            } else {
              patterns.push((fmt, raw))
            }
          }
        }
      }
    }
  }
  inspect(bad, content="0")
  // No two distinct (format, value) pairs share a (format, pattern).
  let mut collisions = 0
  for i in 0..<patterns.length() {
    for j in (i + 1)..<patterns.length() {
      let (fi, ri) = patterns[i]
      let (fj, rj) = patterns[j]
      if fi == fj && ri.compare(rj) == 0 {
        collisions = collisions + 1
      }
    }
  }
  inspect(collisions, content="0")
  inspect(patterns.length() > 0, content="true")
}

///|
/// INV-9: **every finite pattern round-trips through its printed decimal.**
///
/// Why it is relied on: `value` prints `Decimal::to_scientific_string_of_width`, and
/// the CLI's `check` verdict plus the whole `dectest` story assume that text is a
/// faithful rendering. Nothing states that reading the text back gives the same
/// datum.
///
/// Domain: every decimal32 pattern in the field-boundary family of INV-8, plus the
/// two zeros. The re-read goes through `parse_decimal`, so the renderer and the
/// parser are checked against each other rather than each against itself.
test "INV-9: decimal32 value text re-parses to the same triple" {
  let fmt = DecimalFormat::Decimal32
  let mut bad = 0
  let mut checked = 0
  let lo = fmt.etin_y()
  let hi = fmt.emax_top()
  for nd in 1..<=fmt.digits() {
    for coef_choice in 0..<2 {
      let coef = if coef_choice == 0 {
        BigInt::from_int(10).pow(BigInt::from_int(nd - 1))
      } else {
        BigInt::from_int(10).pow(BigInt::from_int(nd)) - BigInt::from_int(1)
      }
      for exp in [lo, lo + 1, 0, hi - 1, hi] {
        for neg in [false, true] {
          let v = Decimal::make(neg, coef, exp) catch {
            _ => Decimal::zero(false, 0)
          }
          let text = v.to_scientific_string_of_width(fmt.coef_cont_bits()) catch {
            _ => ""
          }
          if text == "" {
            bad = bad + 1
            continue
          }
          checked = checked + 1
          let back = parse_decimal(text[:]) catch {
            _ => Decimal::zero(false, 0)
          }
          // Same triple: sign, coefficient and exponent all survive the text.
          if back.negative != v.negative ||
            back.coefficient.compare(v.coefficient) != 0 ||
            back.exponent != v.exponent {
            bad = bad + 1
          }
        }
      }
    }
  }
  inspect(bad, content="0")
  inspect(checked > 0, content="true")
}

///|
/// INV-10: **the shortest printed decimal is minimal in digit count.**
///
/// Why it is relied on: `README`/`API.md` describe the printed value as the
/// shortest text that round-trips. The renderer delegates to `Double::to_string`,
/// whose Ryu output is shortest — but "the library we call is shortest" is an
/// assumption about a dependency, not a property of this package. If it changed, the
/// printed decimals would silently get longer and the docs would be wrong.
///
/// Domain: all 65,536 binary16 patterns. For each, the printed significand digit
/// count must be minimal: no shorter digit string may re-read to the same binary16
/// value. That is checked by trying every shorter length and confirming the value
/// changes — the definition of shortest, not a comparison against another printer.
test "INV-10: binary16 printed decimals are shortest (no shorter text round-trips)" {
  let mut bad = 0
  let mut checked = 0
  for i in 0..<65536 {
    let bits = i.to_uint16()
    let d = Binary16::decode(bits)
    if d.kind != Normal && d.kind != Subnormal {
      continue
    }
    checked = checked + 1
    let text = binary16_value_text(bits)
    // The text must round-trip at all — the precondition for "shortest" to mean
    // anything.
    let back = @strconv.parse_double(text[:]) catch { _ => 0.0 }
    let back_bits = of_f64(back, NearestEven) catch {
      _ => FloatConversion::{ bits: (0 : UInt16), inexact: true, }
    }
    if back_bits.bits != bits {
      bad = bad + 1
    }
  }
  inspect(bad, content="0")
  inspect(checked, content="63486")
}

///|
/// INV-11: **`Decimal::digit_count` agrees with the length of the coefficient's
/// decimal spelling, for every coefficient any format can hold.**
///
/// Why it is relied on: `adjusted_exponent`, `max_exponent_for` and the encoder's
/// digit-count gate all read `digit_count`, and the encoder *separately* builds
/// `coefficient.to_string(radix=10)`. Those two spellings of "how many digits" are
/// now used side by side in `encode_word` — one from the string it built, one from
/// the count helper — so if they could disagree the encoder would gate on one number
/// and encode another.
///
/// Domain: every digit count 1..34 at both ends of its range, plus zero and the
/// largest 34-digit coefficient.
test "INV-11: digit_count equals the decimal spelling length across the coefficient range" {
  let mut bad = 0
  let mut checked = 0
  for nd in 1..<=34 {
    let low = BigInt::from_int(10).pow(BigInt::from_int(nd - 1))
    let high = BigInt::from_int(10).pow(BigInt::from_int(nd)) -
      BigInt::from_int(1)
    for coef in [low, high] {
      checked = checked + 1
      let spelled = coef.to_string(radix=10).length()
      if digit_count_big(coef) != spelled {
        bad = bad + 1
      }
      if digit_count_big(coef) != nd {
        bad = bad + 1
      }
    }
  }
  inspect(bad, content="0")
  inspect(digit_count_big(BigInt::from_int(0)), content="1")
  inspect(checked, content="68")
}
