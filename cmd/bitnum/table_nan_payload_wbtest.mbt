///|
/// BN-34: `table`'s NaN row states one payload twice and the two statements
/// disagree.
///
/// `bitnum table decimal32` prints
///
/// ```
/// 7C0003E7  nan         NaN767                      (quiet NaN, payload 999)
/// ```
///
/// The `value` column is right: it reads the coefficient continuation field as
/// **DPD-encoded decimal digits**, which is what IEEE 754-2008 §3.5.2 puts there
/// and what §5.12.1 renders. `0x3E7` decodes to the triple `(7,6,7)`, so
/// `NaN767`. The parenthetical is where the row stops agreeing with itself: it
/// hands `999` to `Decimal::nan` as a *coefficient*, and the encoder writes that
/// coefficient through `dpd_encode3` — so the bits that reach the wire are the
/// DPD code for the digits `999`, `0x0FF`, not the `7C0003E7` the row names. A
/// reader checking the line against the standard finds one line asserting two
/// different payloads. That is BN-21-2 again (the payload silently absent) but
/// pointing the other way: here it is silently *different*.
///
/// The judgement is the one reworded prose cannot satisfy: for each NaN row, the
/// digits the row shows must **re-encode to the low bits of the hex it names**.
test "table: every NaN row's shown digits re-encode into its own hex" {
  let broken : Array[String] = []
  let mut total_rows = 0
  for name in ["decimal32", "decimal64", "decimal128"] {
    let fmt = match check_format(name) {
      Some(DecimalFmt(f)) => f
      _ => abort("format vanished")
    }
    let text = table_text(DecimalFmt(fmt)) catch { e => abort(e.describe()) }
    let mut nan_rows = 0
    for line in text.split("\n") {
      let cells = line
        .split(" ")
        .filter(fn(s) { s.view().length() > 0 })
        .map(fn(s) { s.to_owned() })
        .collect()
      if cells.length() < 3 {
        continue
      }
      let hex = cells[0]
      if hex.length() != fmt.hex_width() {
        continue
      }
      let shown = cells[2]
      let digits = if shown.has_prefix("sNaN") {
        shown[4:].to_owned()
      } else if shown.has_prefix("NaN") {
        shown[3:].to_owned()
      } else {
        continue
      }
      nan_rows = nan_rows + 1
      // The two statements the row makes about its payload must agree:
      //   (a) the digits `value` shows, which come from DPD-decoding the field;
      //   (b) the integer the parenthetical names, if it names one.
      // (a) is checked against the standard by re-encoding into the hex.
      if digits.length() > 0 && !payload_encodes_into(hex, digits) {
        broken.push(name + " (value vs hex): " + line.to_owned())
      }
      // (b): `(quiet NaN, payload 999)` — the number after `payload ` is what the
      // row claims the field holds. A NaN payload field holds *DPD digits*, so
      // the claim is only true when the digits it names encode to this hex.
      match parenthetical_payload(line.to_owned()) {
        Some(claimed) =>
          if !payload_encodes_into(hex, claimed) {
            broken.push(name + " (parenthetical vs hex): " + line.to_owned())
          }
        None => ()
      }
    }
    // Every format carries the zero-payload row and a non-zero-payload row.
    inspect(nan_rows >= 2, content="true")
    total_rows = total_rows + nan_rows
  }
  inspect(total_rows >= 6, content="true")
  inspect(broken.length(), content="0")
  if broken.length() > 0 {
    inspect(broken[0], content="<none>")
  }
}

///|
/// Does the digit string, read as DPD triples, sit in the payload bits of
/// `hex`? The comparison is windowed to the number of groups the digits need,
/// because a narrower payload is left-padded inside a width-wide field.
fn payload_encodes_into(hex : String, digits : String) -> Bool {
  let groups = (digits.length() + 2) / 3
  let mut code : @bigint.BigInt = @bigint.BigInt::from_int(0)
  let pad = groups * 3 - digits.length()
  for g in 0..<groups {
    let base = g * 3 - pad
    let d1 = digit_at(digits, base)
    let d2 = digit_at(digits, base + 1)
    let d3 = digit_at(digits, base + 2)
    code = (code << 10) + @bigint.BigInt::from_int(@lib.dpd_encode3(d1, d2, d3))
  }
  let mut row : @bigint.BigInt = @bigint.BigInt::from_int(0)
  for i in 0..<hex.length() {
    let d = match hex_digit(hex, i) {
      Some(v) => v
      None => abort("row hex is not hex")
    }
    row = (row << 4) + @bigint.BigInt::from_int(d)
  }
  let mask = (@bigint.BigInt::from_int(1) << (groups * 10)) -
    @bigint.BigInt::from_int(1)
  (row & mask) == code
}

///|
/// The `i`-th digit of a digit string, with an out-of-range position reading as
/// `0` (that is how a payload narrower than its field is padded).
fn digit_at(digits : String, i : Int32) -> Int32 {
  if i < 0 || i >= digits.length() {
    0
  } else {
    match digits.get_char(i) {
      Some(c) => c.to_int() - '0'.to_int()
      None => 0
    }
  }
}

///|
/// The payload integer a row's trailing parenthetical names, if it names one.
///
/// The `table` notes are prose with one machine-readable clause in them —
/// `payload 999` — and that clause is the second half of BN-34's contradiction,
/// so the judgement reads it rather than trusting a reader to notice it.
fn parenthetical_payload(line : String) -> String? {
  let anchor = "payload "
  let mut found : String? = None
  let n = line.length()
  let k = anchor.length()
  let mut i = 0
  while i + k <= n {
    if line[i:i + k] == anchor {
      let mut j = i + k
      let mut stop = false
      while j < n && !stop {
        match line.get_char(j) {
          Some(c) => if c >= '0' && c <= '9' { j = j + 1 } else { stop = true }
          None => stop = true
        }
      }
      if j > i + k {
        found = Some(line[i + k:j].to_owned())
      }
    }
    i = i + 1
  }
  found
}
