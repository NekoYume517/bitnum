///|
/// BN-19-2: `check`'s `value` line is the datum the same command's `value` line
/// would have printed — a NaN's payload included.
///
/// `check` prints a human-readable `value` line next to `in`/`out` so a reader
/// can see *what* round-tripped when the bytes did not. For a decimal NaN that
/// line went through `to_scientific_string`, the width-less entry point, which
/// cannot read the payload digit groups and therefore prints bare `NaN`:
///
/// ```
/// $ bitnum value @lib.Decimal64 7C00000000FF0000
/// sign=0  payload=1671168
/// kind=nan  value=NaN...          (the width-aware line, with the payload)
/// $ bitnum check @lib.Decimal64 7C00000000FF0000
/// out   7C00000000FF0000
/// value NaN                       <- the payload vanished
/// result: round-trip ok
/// ```
///
/// Fix is covered by the renderer checks plus a CLI report-path assertion.
test "check value line: a NaN payload is rendered at the format's field width" {
  let f : @lib.DecimalFormat = @lib.Decimal64
  let payload = 1671168
  let v = @lib.Decimal::nan(false, BigInt::from_int(payload))
  let width_aware = decimal_value_text(f, v)
  let width_less = v.to_scientific_string()
  inspect(width_less, content="NaN")
  inspect(width_aware == width_less, content="false")
  inspect(width_aware.length() > 3, content="true")
}

///|
test "check value line: the infinity-padding family keeps the NaN payload" {
  let formats : Array[@lib.DecimalFormat] = [
    @lib.Decimal32,
    @lib.Decimal64,
    @lib.Decimal128,
  ]
  for f in formats {
    let width = f.nan_payload_bits()
    let payloads : Array[BigInt] = [
      BigInt::from_int(1),
      BigInt::from_int(42),
      (BigInt::from_int(1) << (width - 1)) + BigInt::from_int(7),
    ]
    for p in payloads {
      let v = @lib.Decimal::nan(false, p)
      let raw = f.encode_raw(v) catch { _ => continue }
      let decoded = f.decode_raw(raw)
      inspect(decoded.value.coefficient, content=p.to_string(radix=10))
      let rendered = decimal_value_text(f, decoded.value)
      inspect(rendered.has_prefix("NaN"), content="true")
      if p != BigInt::from_int(0) {
        inspect(rendered == "NaN", content="false")
      }
    }
  }
}

///|
test "check value line: sNaN with a payload is spelled the same way" {
  let f : @lib.DecimalFormat = @lib.Decimal32
  let v : @lib.Decimal = {
    negative: false,
    coefficient: BigInt::from_int(9),
    exponent: 0,
    kind: @lib.DSignalingNan,
  }
  let rendered = decimal_value_text(f, v)
  inspect(rendered.has_prefix("sNaN"), content="true")
  inspect(rendered == "sNaN", content="false")
  inspect(v.to_scientific_string(), content="sNaN")
}

///|
test "check reports the decimal64 NaN payload value line" {
  let report = check_report("decimal64", "7C000000000049C5")
  inspect(report.code, content="0")
  inspect(report.err.length(), content="0")
  assert_true(report.out.any(fn(line) { line == "value NaN12345" }))
  assert_true(report.out.contains("result: round-trip ok"))
}
