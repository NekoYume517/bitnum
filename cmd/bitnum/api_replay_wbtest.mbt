// BN-30 — `API.md` quotes `$ bitnum …` runs of its own, and nothing replayed them.
//
// `demo_replay_wbtest.mbt` holds `docs/DEMO.md`'s blocks to the tool's output. The
// three runs quoted in `API.md` were never compared, and the one about the NaN
// payload render width quoted a line the tool cannot print:
//
//     $ bitnum check decimal32 7DFFFFFF
//     value NaN891999999        # 多了三位，来自字段上方的 5 位
//
// At that time `check` printed no `value` line on its `round-trip ok` branch at
// all — `report_bits_check` was three `println`s, in the first commit as in that
// one — and a NaN pattern could reach neither of the branches that did print one:
// the redundant-DPD branch needs `redundant_groups > 0`, which `decode_raw` only
// counts for finite data, and the other branch needs the datum to be Infinity. So
// the "两个出口给出不同后缀" observation in that paragraph was an observation of the
// *function* `decimal_value_text` — what `four_paths_agree_wbtest.mbt` compares —
// written down as if a CLI run had shown it. A reader who copies the command gets
// the report `check` really produces.
//
// (`a07d350` later gave the NaN round-trip the `value` line `API.md` §6 documents,
// which is why the line-set assertions below expect four lines for a NaN payload
// and three for everything else.)
//
// The judgement is the block (every quoted run, replayed) and the shape (which
// branch prints how many lines), not a count of anything.
//
// Like the DEMO replay, this file reads the *product* report builders
// (`value_report` / `check_report`), which are the bodies of `cmd_value` /
// `cmd_check` themselves — there is no second spelling of the formatting.

///|
/// The block after each `$ bitnum …` line of `API.md` must be the report the tool
/// produces for that command. Three runs are quoted today; the number is asserted
/// so a block that stops being quoted cannot make this pass by comparing nothing.
test "api: every bitnum run quoted in API.md is the tool's output" {
  let api = @fs.read_file_to_string("API.md") catch {
    _ => fail("API.md is unreadable from the test's working directory")
  }
  let lines = api.split("\n").collect()
  let mut compared = 0
  let mut i = 0
  while i < lines.length() {
    let head = lines[i].trim().to_owned()
    if head.has_prefix("$ bitnum ") {
      match api_split_run(head[9:].trim().to_owned()) {
        None =>
          fail("API.md quotes `\{head}` in a shape this replay cannot parse")
        Some((sub, format, arg)) => {
          // The quoted output runs to the next command, the closing fence, or a
          // blank line — whichever comes first, exactly as the document lays it out.
          let want : Array[String] = []
          let mut j = i + 1
          let mut stop = false
          while j < lines.length() && not(stop) {
            let raw = lines[j].trim().to_owned()
            if raw.has_prefix("$ bitnum ") || raw == "```" || raw == "" {
              stop = true
            } else {
              want.push(api_strip_comment(raw))
              j = j + 1
            }
          }
          let got = demo_expected_lines(demo_case(sub, format, arg))
          if got.join("\n") != want.join("\n") {
            println("API.md block at `\{head}` differs from the tool")
          }
          inspect(got.join("\n"), content=want.join("\n"))
          compared = compared + 1
          i = j
        }
      }
    } else {
      i = i + 1
    }
  }
  inspect(compared, content="3")
}

///|
/// The line set of a `check` report includes a value line for NaNs, so the
/// payload renderer is visible to users even on a byte-identical roundtrip.
test "check: NaN and lossy branches print a value line" {
  // Binary round trips and ordinary finite decimals have no value line.
  let ok_cases : Array[(String, String)] = [
    ("binary16", "7E00"),
    ("bfloat16", "7FBF"),
    ("decimal64", "A2300000000003D0"),
  ]
  for c in ok_cases {
    let report = check_report(c.0, c.1)
    inspect(report.code, content="0")
    inspect(report.err.length(), content="0")
    inspect(report.out.length(), content="3")
    inspect(api_value_line_index(report.out), content="-1")
  }
  for
    c in [
      ("decimal32", "7DFFFFFF"),
      ("decimal64", "7C000000000049C5"),
      ("decimal128", "7C0000000000000000000000000000C5"),
    ] {
    let report = check_report(c.0, c.1)
    inspect(report.code, content="0")
    inspect(report.err.length(), content="0")
    assert_true(report.out.any(fn(line) { line.has_prefix("value NaN") }))
  }
  // The two branches that also explain a loss: a non-canonical DPD group, and the
  // Infinity family's ignored bits.
  for c in [("decimal32", "2250016E"), ("decimal32", "79000000")] {
    let report = check_report(c.0, c.1)
    inspect(report.code, content="1")
    inspect(report.out.length(), content="4")
    inspect(api_value_line_index(report.out), content="2")
  }
  // `value` shares the same coefficient-continuation-width rendering.
  let vreport = value_report("decimal64", "7C000000000049C5")
  inspect(vreport.code, content="0")
  inspect(vreport.out.join("\n").contains("value=NaN12345"), content="true")
}

///|
/// `<sub> <format> <arg…>` as the document writes it. `None` when there is no
/// third field, so a malformed quote fails loudly instead of comparing the wrong
/// command's output.
fn api_split_run(body : String) -> (String, String, String)? {
  let first = api_space_at(body, 0)
  if first < 0 {
    return None
  }
  let second = api_space_at(body, first + 1)
  if second < 0 {
    return None
  }
  Some(
    (
      body[0:first].to_owned(),
      body[first:second].trim().to_owned(),
      body[second:].trim().to_owned(),
    ),
  )
}

///|
/// Index of the first space at or after `from`, or -1.
fn api_space_at(text : String, from : Int32) -> Int32 {
  for i in from..<text.length() {
    match text.get_char(i) {
      Some(' ') => return i
      _ => ()
    }
  }
  -1
}

///|
/// A quoted line without its trailing `# …` note. The note is prose about the
/// output, not output: `# 多了三位，来自字段上方的 5 位` is exactly the kind of
/// aside that used to sit next to a line the tool never printed.
fn api_strip_comment(line : String) -> String {
  for i in 1..<line.length() {
    match (line.get_char(i), line.get_char(i - 1)) {
      (Some('#'), Some(' ')) => return line[0:i].trim().to_owned()
      _ => ()
    }
  }
  line
}

///|
/// Index of the report line that starts with `value `, or -1.
fn api_value_line_index(lines : Array[String]) -> Int32 {
  for i in 0..<lines.length() {
    if lines[i].has_prefix("value ") {
      return i
    }
  }
  -1
}
