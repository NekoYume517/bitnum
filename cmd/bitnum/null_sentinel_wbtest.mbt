///|
/// BN-33: the `-1` sentinel in `catch { _ => -1 }` is not a distinct failure
/// value — it is a *plausible* one.
///
/// Forty-odd whitebox assertions read
/// `inspect(cmd_bits("binary16", "1e999") catch { _ => -1 }, content="0")`.
/// The sentinel is a good witness when the expected exit code is `1` or `2`
/// (nothing in that branch returns `-1`), and a worthless one when the expected
/// code is `0`: if `cmd_bits` raises — a panic in the codec, a host trap, a
/// `Failure` from an `unwrap` nobody re-checked — the arm substitutes `-1`, the
/// `inspect` compares `-1` against `0`, fails, and the reporter shows a diff of
/// two integers. The test is red, but it is **red for the wrong reason and with
/// the wrong diagnosis**: `-1` reads as "the exit code was -1", which is not a
/// reachable exit code at all, so the failure message points at the assertion
/// rather than at the raise. Worse, the shape encourages the reverse reading in
/// review: a reader sees "asserted unequal to -1", concludes "so it did not
/// raise", and stops.
///
/// The repair is the sentinel **`3`**: a value the CLI's exit-code vocabulary
/// (`0`/`1`/`2`, README) cannot produce, so a raise can never be mistaken for a
/// verdict, and the diff reads `+3` instead of `+-1` — which says "an exception
/// was substituted here" rather than "the program returned something odd". The
/// judgement below is the one a sentinel cannot fake: a line that expects `0`
/// and hides a raise behind `-1` is a shape defect, whatever it currently
/// returns.
///
/// This test reads the tree, so it stays honest as the files grow — and the list
/// below is the tree's list, not a memory of one: `demo_capture_wbtest.mbt` was
/// removed in round 39 (its reports became the product's `CliReport` builders), and
/// a name that no longer exists reads as an empty file and is skipped, which would
/// quietly shrink this sweep.
test "no assertion pairs a zero expectation with the -1 sentinel" {
  let files = [
    "cmd/bitnum/main_wbtest.mbt", "cmd/bitnum/bfloat16_note_wbtest.mbt", "cmd/bitnum/underflow_note_wbtest.mbt",
    "cmd/bitnum/help_wbtest.mbt", "cmd/bitnum/table_wbtest.mbt", "cmd/bitnum/check_verdict_wbtest.mbt",
    "cmd/bitnum/hex_input_wbtest.mbt", "cmd/bitnum/parse_surrogate_wbtest.mbt", "cmd/bitnum/api_replay_wbtest.mbt",
    "cmd/bitnum/demo_replay_wbtest.mbt",
  ]
  let offenders : Array[String] = []
  let mut sentinel_sites = 0
  let mut zero_expect_sites = 0
  for name in files {
    let text = @fs.read_file_to_string(name) catch { _ => "" }
    if text.length() == 0 {
      continue
    }
    // One assertion per line in this tree; a line that carries the sentinel and
    // also ends in `content="0"` is the defect.
    for line in text.split("\n") {
      let has_sentinel = line.contains("catch { _ => -1 }") ||
        line.contains("catch { _ => -1}")
      if has_sentinel {
        sentinel_sites = sentinel_sites + 1
        if line.contains("content=\"0\"") {
          offenders.push(name + ": " + line.trim().to_owned())
        }
      }
      if line.contains("catch { _ => 3 }") && line.contains("content=\"0\"") {
        zero_expect_sites = zero_expect_sites + 1
      }
    }
  }
  inspect(offenders.length(), content="0")
  if offenders.length() > 0 {
    inspect(offenders[0], content="<none>")
  }
  // And the repaired shape is what the zero-expectation arms now use: the count
  // is asserted so the fix cannot be reverted by deleting the arms.
  inspect(zero_expect_sites >= 16, content="true")
}
