///|
/// Hot-path benchmarks: the four CLI shapes (`value` / `bits` / `table` / `check`)
/// over the four corpora the audit asked for.
///
/// Each block measures one *path*, not one function, so a number can be compared
/// like for like. Input corpora come from `bench_corpus_test.mbt` and are built
/// outside the timed closure.
///
/// Run: `moon bench --release --target wasm` (or `wasm-gc` / `js`).

///|
/// Every 16-bit pattern, 0x0000..0xFFFF — the exhaustive binary domain.
fn all_patterns() -> Array[UInt16] {
  Array::makei(65536, i => i.to_uint16())
}

///|
fn conversion_or_zero(x : Double, mode : RoundingMode, bf : Bool) -> UInt16 {
  let conv = if bf {
    bfloat16_of_f64(x, mode)
  } else {
    of_f64(x, mode) catch {
      _ => FloatConversion::{ bits: (0 : UInt16), inexact: false, }
    }
  }
  conv.bits
}

///|
test "bench P1 value/binary16 — 65536 describe_binary16" (it : @bench.T) {
  let pats = all_patterns()
  it.bench(fn() {
    let mut acc = 0
    for p in pats {
      acc = acc + describe_binary16(p).length()
    }
    it.keep(acc)
  })
}

///|
test "bench P2 value/bfloat16 — 65536 describe_bfloat16" (it : @bench.T) {
  let pats = all_patterns()
  it.bench(fn() {
    let mut acc = 0
    for p in pats {
      acc = acc + describe_bfloat16(p).length()
    }
    it.keep(acc)
  })
}

///|
test "bench P3 bits/binary16 — 65536 of_f64" (it : @bench.T) {
  let pats = all_patterns()
  let values : Array[Double] = Array::new(capacity=65536)
  for p in pats {
    values.push(Binary16::decode(p).to_f64())
  }
  it.bench(fn() {
    let mut acc = 0
    for v in values {
      acc = acc + conversion_or_zero(v, NearestEven, false).to_int()
    }
    it.keep(acc)
  })
}

///|
test "bench P4 bits/bfloat16 — 65536 bfloat16_of_f64" (it : @bench.T) {
  let pats = all_patterns()
  let values : Array[Double] = Array::new(capacity=65536)
  for p in pats {
    values.push(BFloat16::decode(p).to_f64())
  }
  it.bench(fn() {
    let mut acc = 0
    for v in values {
      acc = acc + conversion_or_zero(v, NearestEven, true).to_int()
    }
    it.keep(acc)
  })
}

///|
test "bench P5 printed/binary16 — 65536 shortest round-trip" (it : @bench.T) {
  let pats = all_patterns()
  it.bench(fn() {
    let mut acc = 0
    for p in pats {
      acc = acc + binary16_value_text(p).length()
    }
    it.keep(acc)
  })
}

///|
test "bench P6 printed/bfloat16 — 65536 shortest round-trip" (it : @bench.T) {
  let pats = all_patterns()
  it.bench(fn() {
    let mut acc = 0
    for p in pats {
      acc = acc + bfloat16_value_text(p).length()
    }
    it.keep(acc)
  })
}

///|
test "bench P7 bits/decimal — 1M parse_decimal" (it : @bench.T) {
  let literals = decimal_literal_corpus(250_000)
  it.bench(fn() {
    let mut acc = 0L
    for _ in 0..<4 {
      for text in literals {
        let d = parse_decimal(text[:]) catch { _ => Decimal::zero(false, 0) }
        acc = acc + d.exponent.to_int64()
      }
    }
    it.keep(acc)
  })
}

///|
test "bench P8 bits/decimal64 — 1M parse + encode_bytes" (it : @bench.T) {
  let literals = decimal_literal_corpus(250_000)
  it.bench(fn() {
    let mut acc = 0
    for _ in 0..<4 {
      for text in literals {
        let d = parse_decimal(text[:]) catch { _ => Decimal::zero(false, 0) }
        let b = DecimalFormat::encode_bytes(DecimalFormat::Decimal64, d) catch {
          _ => Bytes::make(8, 0)
        }
        acc = acc + b.length()
      }
    }
    it.keep(acc)
  })
}

///|
test "bench P9 value/decimal — 100k describe_decimal" (it : @bench.T) {
  let wire = wire_hex_corpus(decimal_wire_corpus(100_000))
  it.bench(fn() {
    let mut acc = 0
    for entry in wire {
      let (fmt, hex) = entry
      let raw = fmt.from_hex(hex) catch { _ => BigInt::from_int(0) }
      acc = acc + (describe_decimal(fmt, raw) catch { _ => "" }).length()
    }
    it.keep(acc)
  })
}

///|
test "bench P10 check/decimal — 100k from_hex + decode + encode" (
  it : @bench.T,
) {
  let wire = wire_hex_corpus(decimal_wire_corpus(100_000))
  it.bench(fn() {
    let mut acc = 0
    for entry in wire {
      let (fmt, hex) = entry
      let raw = fmt.from_hex(hex) catch { _ => BigInt::from_int(0) }
      let decoded = fmt.decode_raw(raw) catch {
        _ =>
          DecodedDecimal::{
            value: Decimal::zero(false, 0),
            redundant_groups: 0,
          }
      }
      let back = fmt.encode_raw(decoded.value) catch {
        _ => BigInt::from_int(0)
      }
      if back.compare(raw) == 0 {
        acc = acc + 1
      }
    }
    it.keep(acc)
  })
}

///|
test "bench P11 bits/decimal128 — 100k encode_bytes of 34-digit" (
  it : @bench.T,
) {
  let coef = BigInt::from_string("1234567890123456789012345678901234", radix=10)
  let v = Decimal::make(false, coef, -17)
  it.bench(fn() {
    let mut acc = 0
    for _ in 0..<100_000 {
      let b = DecimalFormat::encode_bytes(DecimalFormat::Decimal128, v) catch {
        _ => Bytes::make(16, 0)
      }
      acc = acc + b.length()
    }
    it.keep(acc)
  })
}
