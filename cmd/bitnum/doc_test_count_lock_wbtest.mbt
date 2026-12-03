// The test count in the documents must equal the number of `test` blocks the source
// tree actually contains.
//
// Round 19 established the rule ("the number in the docs is the number `moon test`
// prints"), and round 20 broke it again: two tests were added and `README.md` /
// `docs/DEMO.md` still said 195. `demo_replay_wbtest.mbt` cannot catch this — it
// replays the `$ bitnum …` blocks, and a `$ moon test` block cannot replay itself.
//
// What is locked here instead is the *derivation*: one `test "…" {` block per test
// in `moon test`'s total, so counting them in the tree is the same number. That is
// observable without running the suite, so the document claim can be checked from
// inside the suite — no build cache, no task counts, no external process.
//
// Both documents must agree with the tree, and with each other: a stale count in one
// of them is the failure this file exists to catch.
//
// Round 39: the count has a **third** copy in `docs/DEMO.md` §7 — the coverage
// table's own opening sentence (`N 条测试的覆盖规模`) — and that one was still at
// 242 while both `Total tests:` blocks in the same file said 244. The second test
// below reads it with the same derivation, so all three copies move together.

///|
/// The test-block count of the tracked source tree, from the package's own view of
/// its files. `@fs` is available here (this is the `cmd` package), and the two source
/// directories are the only ones that can hold tests in this repository.
///
/// **A benchmark block is a `test` block and is not a test.** `moon bench` runs
/// `test "…" (it : @bench.T) {` blocks; `moon test` does not, so they are absent from
/// the `Total tests:` line the documents quote. The derivation above ("one `test "`
/// block per test in the total") therefore has to name the exception, or adding a
/// benchmark silently moves the number the documents are supposed to match —
/// measured: with eleven benchmark blocks in `src/`, `moon test` printed
/// `Total tests: 249` while this counter answered 260.
///
/// The marker is the parameter list, not the name: `(it : @bench.T)` is what makes
/// the block a benchmark, and giving it a name that contained "bench" would change
/// nothing. `moonbitlang/x/crypto` spells its benchmarks the same way.
fn test_block_count() -> Int32 raise {
  let mut total = 0
  for dir in ["src", "cmd/bitnum"] {
    for name in @fs.read_dir(dir) {
      if name.has_suffix(".mbt") {
        let text = @fs.read_file_to_string("\{dir}/\{name}")
        for line in text.split("\n") {
          // `test "…" {` at column 0; `wbtest`/`inspect` lines never start with it.
          if line.has_prefix("test \"") {
            if line.contains("@bench.T") {
              // A benchmark: run by `moon bench`, invisible to `moon test`.
              continue
            }
            total = total + 1
          }
        }
      }
    }
  }
  total
}

///|
/// The number a document's `$ moon test` block quotes, or -1 when the block is
/// missing (a missing block is a bigger problem than a stale one, and must not read
/// as "zero tests").
fn quoted_total(doc : String) -> Int32 raise {
  let text = @fs.read_file_to_string(doc)
  for line in text.split("\n") {
    let trimmed = line.trim_start()
    if trimmed.has_prefix("Total tests:") {
      // `Total tests: 201, passed: 201, failed: 0.`
      let rest = trimmed[13:].trim_start()
      let mut digits = ""
      for ch in rest.to_array() {
        if ch >= '0' && ch <= '9' {
          digits = digits + ch.to_string()
        } else {
          break
        }
      }
      if digits != "" {
        return @strconv.parse_int(digits[:]) catch { _ => -1 }
      }
    }
  }
  -1
}

///|
test "docs: the quoted test count equals the number of test blocks in the tree" {
  let actual = test_block_count() catch { _ => -1 }
  // Sanity: the tree really has tests, so a broken reader cannot pass as `0 == 0`.
  assert_true(actual > 150)
  let readme = quoted_total("README.md") catch { _ => -1 }
  let demo = quoted_total("docs/DEMO.md") catch { _ => -1 }
  if readme != actual {
    fail("README.md quotes \{readme} tests, the tree has \{actual}")
  }
  if demo != actual {
    fail("docs/DEMO.md quotes \{demo} tests, the tree has \{actual}")
  }
}

///|
/// The coverage table's opening sentence quotes the total a **third** way —
/// `N 条测试的覆盖规模（不是"N 个断言"，是 N 条测试里有几条是穷举）` — and unlike the two
/// `Total tests:` blocks that one was read by nothing. Round 39 raised the total to
/// 244, rewrote both blocks, and left this sentence at 242, so `docs/DEMO.md` §7
/// contradicted itself two paragraphs apart: `$ moon test` said 244 and the very
/// next paragraph described the scale of 242 tests. Same family as BN-21-2 (a
/// parenthetical that never added up) and the round-19 count drift: a number in
/// prose that no reader computes.
///
/// The judgement is the same derivation as above — the tree's own `test "` blocks —
/// applied to the third copy, and the sentence must still be there (a deleted
/// sentence would otherwise read as "nothing to check").
test "docs: the coverage table's prose count is the tree's test-block count" {
  let demo = @fs.read_file_to_string("docs/DEMO.md")
  let actual = test_block_count() catch { _ => -1 }
  let mut claimed = -1
  for line in demo.split("\n") {
    let l = line.to_owned()
    if not(l.contains("条测试的覆盖规模")) {
      continue
    }
    // The number is the first run of digits on the line; the parenthetical repeats
    // it twice more, so only the leading one is read here.
    let mut digits = ""
    for ch in l.to_array() {
      if ch >= '0' && ch <= '9' {
        digits = digits + ch.to_string()
      } else if digits != "" {
        break
      }
    }
    claimed = @strconv.parse_int(digits[:]) catch { _ => -2 }
    println("docs/DEMO.md coverage prose claims \{claimed} tests")
  }
  if claimed == -1 {
    fail("docs/DEMO.md no longer states the coverage table's test count")
  }
  if claimed != actual {
    fail(
      "docs/DEMO.md's coverage table says \{claimed} 条测试, the tree has \{actual}; its own `$ moon test` block quotes the other number",
    )
  }
}
