///|
/// BN-35（2026-11-30）：`moonbitlang/x/fs` 只能给测试用，不能成为库的依赖。
///
/// ## 为什么这条要存在
///
/// `@fs` 在本仓**只出现在黑盒测试**里（`api_signature_test` / `backend_table_pattern_test`
/// / `decimal_vector_test` / `payload_bit_count_test` / `vector_test` / `version_lock_test`），
/// 库代码一处都没用。但 `src/moon.pkg` 一度把它写成**普通 import**，于是：
///
/// 1. `src.mi`（库包的接口文件）里真的记下了 `moonbitlang/x/fs` —— 实测：
///    普通 import 时 `src.mi` 含 `moonbitlang/x/fs`；改成 `for "test"` 后不含。
///    也就是说每个 `moon add NekoYume517/bitnum` 的消费者都被拉进了文件系统依赖，
///    而它只想算个浮点。
/// 2. `fs` 依赖宿主文件系统；wasm-gc / js 这类没有宿主 FS 的目标上，库能否构建
///    全看 `fs` 在该后端的实现。纯数值库不该把自己的可构建性押在别人的文件系统上。
///
/// ## 这条判据在守什么
///
/// - **A. 意图的声明面**：`src/moon.pkg` 里 `moonbitlang/x/fs` 必须落在 `for "test"`
///   那个 import 块里。这是本文件的主体。
/// - **B. 意图的可执行面**：库代码里不能再出现 `@fs` —— 这条**不需要额外测试**，
///   因为 `for "test"` 之后编译器自己会拒绝：库代码引用未导入的包是编译错误。
///   改回普通 import 的唯一效果，就是让 B 重新变成可以悄悄违反，所以 A 守住即可。
///
/// 反向（证伪）：把 `for "test"` 删掉，本测试必须红。
test "BN-35: x/fs is imported for tests only, never by the library" {
  let manifest = @fs.read_file_to_string("src/moon.pkg") catch {
    _ => abort("cannot read src/moon.pkg")
  }
  // 只按行处理，不做块解析：moon.pkg 的形态是固定的
  //   import {            <- 块开始
  //     "moonbitlang/x/fs",
  //   } for "test"        <- 块结束行（带修饰）
  // 所以「含 fs 的那一行」之后最近的、以 `}` 开头的行，就是它的块结束行。
  let lines : Array[String] = manifest
    .split("\n")
    .map(fn(l) { l.trim().to_owned() })
    .collect()
  let mut fs_index : Int32 = -1
  for i, text in lines {
    if text == "\"moonbitlang/x/fs\"," {
      fs_index = i
    }
  }
  if fs_index < 0 {
    fail(
      "src/moon.pkg no longer imports moonbitlang/x/fs at all — six blackbox tests read moon.mod / examples/vectors-*.tsv / pkg.generated.mbti through @fs and would stop compiling, so deleting the import is not a way to satisfy this rule",
    )
  }
  // 从 fs 那行往下找块结束行
  let mut close_index : Int32 = -1
  let mut j = fs_index + 1
  while j < lines.length() {
    if lines[j].has_prefix("}") {
      close_index = j
      break
    }
    j = j + 1
  }
  if close_index < 0 {
    fail(
      "src/moon.pkg: the import block around \"moonbitlang/x/fs\" never closes",
    )
  }
  if not(lines[close_index].contains("for \"test\"")) {
    fail(
      "src/moon.pkg imports moonbitlang/x/fs without `for \"test\"` (block closes with: \{lines[close_index]}). The library itself never uses @fs; a plain import makes every consumer depend on the file system and puts the published package's buildability in the hands of a host-FS-only backend.",
    )
  }
}
