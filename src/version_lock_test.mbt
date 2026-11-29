///|
/// BN-29: the exported `version` constant was one release behind the package it
/// is compiled into.
///
/// `pub let version : String = "0.1.0"` is the only thing a downstream can print
/// when it is asked "which bitnum is this", and it was the one string in the
/// repository that no document, no `chore(release)` and no test looked at: the
/// 0.1.0 → 0.1.1 publish (BN-24) bumped `moon.mod`, the README and the tag, and
/// this constant kept saying 0.1.0. Nothing else can catch that — the number is a
/// literal, so the compiler has nothing to disagree with.
///
/// The judgement reads the **manifest**, which is the authority `moon add`
/// resolves and the registry hashes, rather than a second copy of the number
/// written into this test: a hard-coded expectation here would be the same drift
/// in a different file, and would go stale on the next release too.
test "the exported version string is the package version" {
  let manifest = @fs.read_file_to_string("moon.mod") catch {
    _ => fail("moon.mod is unreadable from the test's working directory")
  }
  let declared = manifest_version(manifest)
  // A parse that produced nothing would make the comparison above vacuous for a
  // package that also exported the empty string, so the manifest's own shape is
  // checked first.
  if declared.split(".").collect().length() != 3 {
    fail("moon.mod's version field parsed as '\{declared}', not as X.Y.Z")
  }
  if version != declared {
    fail("pub let version is \{version}, moon.mod declares \{declared}")
  }
  inspect(version, content=declared)
}

///|
/// The value of the manifest's `version = "…"` field.
///
/// A nine-line scan rather than a TOML reader: this package depends on no TOML
/// parser, and the file it reads is the one the repository ships.
fn manifest_version(manifest : String) -> String {
  for line in manifest.split("\n") {
    let text = line.trim()
    if text.has_prefix("version") {
      let parts = text.split("\"").collect()
      if parts.length() >= 2 {
        return parts[1].to_owned()
      }
    }
  }
  ""
}
