///|
/// Deterministic input corpora for the hot-path benchmarks.
///
/// Every generator is a pure function of its seed, so the "before" and "after"
/// tables are measured on byte-identical input. Nothing here is random: a
/// benchmark whose input changes between runs measures the generator, not the
/// codec.

///|
/// A 64-bit LCG (Knuth's MMIX constants). `Int64` arithmetic wraps in MoonBit, so
/// this is deterministic on every backend; `Double`-based sampling would not be.
fn lcg_next(state : Int64) -> Int64 {
  state * 6364136223846793005L + 1442695040888963407L
}

///|
/// A value in `[lo, hi]`, drawn from and advancing `state`.
fn lcg_range(state : Int64, lo : Int32, hi : Int32) -> (Int32, Int64) {
  let next = lcg_next(state)
  let span = hi - lo + 1
  // The high half of the word: the low bits of an LCG are the weakest.
  let bits = ((next >> 32) & 0x7FFFFFFFL).to_int()
  (lo + bits % span, next)
}

///|
/// One decimal literal of `digits` significant digits, an optional fraction, and
/// an optional exponent — the shape `parse_decimal` accepts.
///
/// `kind` selects the family so the corpus covers more than one numeral shape:
///   0 integer, 1 fraction, 2 integer + exponent, 3 fraction + exponent.
fn make_decimal_literal(
  state : Int64,
  digits : Int32,
  kind : Int32,
) -> (String, Int64) {
  let sb = StringBuilder::new()
  let mut st = state
  let (sign, s1) = lcg_range(st, 0, 3)
  st = s1
  if sign == 0 {
    sb.write_char('-')
  }
  let (lead, s2) = lcg_range(st, 1, 9)
  st = s2
  sb.write_char(Char::from_int('0'.to_int() + lead))
  for _ in 1..<digits {
    let (d, s) = lcg_range(st, 0, 9)
    st = s
    sb.write_char(Char::from_int('0'.to_int() + d))
  }
  if kind == 1 || kind == 3 {
    // Insert the point one digit from the right, so the fraction is non-empty.
    let text = sb.to_string()
    let cut = text.length() - 1
    let out = StringBuilder::new()
    for i in 0..<text.length() {
      if i == cut {
        out.write_char('.')
      }
      out.write_char(text.get_char(i).unwrap())
    }
    sb.reset()
    sb.write_string(out.to_string())
  }
  if kind >= 2 {
    sb.write_char('e')
    let (eneg, s4) = lcg_range(st, 0, 2)
    st = s4
    if eneg == 0 {
      sb.write_char('-')
    } else if eneg == 1 {
      sb.write_char('+')
    }
    let (ev, s5) = lcg_range(st, 0, 400)
    st = s5
    sb.write_string(ev.to_string())
  }
  (sb.to_string(), st)
}

///|
/// `count` decimal literals, 1..34 significant digits each, cycling the four
/// numeral shapes. 34 is decimal128's precision, so the widest case is present.
fn decimal_literal_corpus(count : Int32) -> Array[String] {
  let out : Array[String] = Array::new(capacity=count)
  let mut st = 20261203L
  for i in 0..<count {
    let (digits, s1) = lcg_range(st, 1, 34)
    st = s1
    let (text, s2) = make_decimal_literal(st, digits, i % 4)
    st = s2
    out.push(text)
  }
  out
}

///|
/// `count` canonical wire patterns, cycled across decimal32/64/128.
///
/// Canonical by construction: each pattern is `encode_raw` of a value this package
/// just built, so a `check` run over the corpus never hits a redundant DPD group
/// and never hits an exponent ceiling — the corpus measures the codec, not the
/// rejection paths.
fn decimal_wire_corpus(count : Int32) -> Array[(DecimalFormat, BigInt)] {
  let out : Array[(DecimalFormat, BigInt)] = Array::new(capacity=count)
  let mut st = 7777777777L
  for i in 0..<count {
    let fmt = match i % 3 {
      0 => DecimalFormat::Decimal32
      1 => DecimalFormat::Decimal64
      _ => DecimalFormat::Decimal128
    }
    let (nd, s1) = lcg_range(st, 1, fmt.digits())
    st = s1
    let sb = StringBuilder::new()
    let (lead, s2) = lcg_range(st, 1, 9)
    st = s2
    sb.write_char(Char::from_int('0'.to_int() + lead))
    for _ in 1..<nd {
      let (d, s) = lcg_range(st, 0, 9)
      st = s
      sb.write_char(Char::from_int('0'.to_int() + d))
    }
    let coef = BigInt::from_string(sb.to_string(), radix=10)
    let lo = fmt.etin_y()
    let hi = fmt.max_exponent_for(coef)
    let (negative, s3) = lcg_range(st, 0, 1)
    st = s3
    let (exp, s4) = lcg_range(st, lo, hi)
    st = s4
    let raw = fmt.encode_raw(Decimal::make(negative == 1, coef, exp)) catch {
      _ => BigInt::from_int(0)
    }
    out.push((fmt, raw))
  }
  out
}

///|
/// The hex spelling of a wire corpus, so the benchmark runs the same bytes the
/// CLI's `value` / `check` subcommands receive.
fn wire_hex_corpus(
  corpus : Array[(DecimalFormat, BigInt)],
) -> Array[(DecimalFormat, String)] {
  let out : Array[(DecimalFormat, String)] = Array::new(
    capacity=corpus.length(),
  )
  for entry in corpus {
    let (fmt, raw) = entry
    out.push((fmt, fmt.to_hex(raw)))
  }
  out
}
