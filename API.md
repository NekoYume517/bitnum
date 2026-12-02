# bitnum — API 契约

> 本文件记录的是**实际存在的**公开 API。签名逐条取自 `src/pkg.generated.mbti`
> （`moon info` 生成），不是设计稿。要复核：`moon info` 后看 `src/pkg.generated.mbti`。

模块名：`NekoYume517/bitnum`，库包：`src`，CLI 包：`cmd/bitnum`。

## 0. 全局约定

**不猜。** 无法精确表示时，要么返回带定位信息的错误，要么按**显式传入的**舍入模式
舍入并把结果标成 `inexact`。这两种结果不混用（PLAN.md §1.3）。

**位序按 IEEE 754-2008 §3.4**：整个编码视为无符号整数，最高位为符号位。

**不含 `moonbitlang/x/decimal`**：十进制三元组用 core 的 `BigInt` 自己实现
（PLAN.md §1.4）。

**BID 编码不在范围内**，理由见 PLAN.md §4.5，本文不提供相关 API。

## 1. 公共词汇 `src/bits.mbt`

```moonbit
pub(all) enum RoundingMode {
  NearestEven      // 就近，平局取偶
  NearestAway      // 就近，平局远离零
  TowardZero
  TowardPositive
  TowardNegative
} derive(Eq, Debug)

pub(all) enum FloatClass { Zero; Subnormal; Normal; Infinity; Nan } derive(Eq, Debug)
pub fn FloatClass::label(Self) -> String        // "zero" / "subnormal" / ...

pub(all) struct FloatConversion {
  bits : UInt16      // 结果位模式
  inexact : Bool     // 源值是否被舍入
} derive(Eq, Debug)

pub fn datum_class_label(FloatClass) -> String  // IEEE §2.1.3 粗分类："finite" / "infinity" / "nan"
```

`FloatClass` 与 `datum_class_label` **同时存在且都不多余**：前者区分次正规数与正规数，
后者是标准 §2.1.3 的 *class*（zero / subnormal / normal 统称 finite）。CLI 两处都打印 ——
`kind=finite` 配指数行的 `(subnormal)`。

位工具（公开供审计，不是内部函数）：

```moonbit
pub fn popcount64(UInt64) -> Int
pub fn clz64(UInt64) -> Int              // 零返回 64，故 bit_length64(0) == 0
pub fn bit_length64(UInt64) -> Int
pub fn low_mask64(Int) -> UInt64         // n<=0 → 0，n>=64 → 全 1（容器极限，不是钳制）
pub fn pow2_exact(Int) -> Double raise BitnumError   // 域 [-1074, 1023]，域外报错
pub fn bit_length_big(BigInt) -> Int
pub fn big_slice(BigInt, Int, Int) -> BigInt       // 非负整数的位窗；空窗口 → 0（见下）
pub fn big_splice(BigInt, BigInt, Int) -> BigInt   // 实现即文档里的 `from << width | to`；width < 0 钉 0
pub fn digit_count_big(BigInt) -> Int
pub fn zero_of_sign(Bool) -> Double
pub fn infinity_double() -> Double
pub fn quiet_nan_double() -> Double
```

`pow2_exact` 用精确的构造/折半构建，因为 libm 的 `pow` 只保证 1 ulp 内准确 —— 那个精度不足以
声称 65536 项 binary16 表精确。

**正规区间走位模式构造，不走算术**（2026-11-30 工具链 1.0 审计，BN-p）。`k >= -1022` 由私有的
`pow2_normal` 处理：有偏阶码 `k + 1023` 左移 52 位再 `reinterpret_as_double`，一次移位、一条
浮点指令都不执行，所以结果**按定义**就是 2 的幂，且与后端无关。理由是实测出来的两条：

1. 只经过 `reinterpret_*` 和整数常量的 `Float`/`Double` 会被后端原样重发，模式不变；算术结果不是。
   js 后端只有一种 number 类型，`Float` 是 binary64 算完再窄化，wasm 的 `f32` 有自己的舍入。
   `Binary16::to_f64` 原来「先算 Double 再窄化成 Float」的写法，在 `moonc v1.0.0-rc1` 的 js
   后端上 65536 个模式里有 2 个丢了最后一位。
2. 代价：折半是 `|k|` 次迭代，构造是一次移位。

次正规尾巴 `[-1074, -1023]` 借不到阶码域，仍然走 `pow2_doubling`；它最多 52 次，而且**必须**
留在算术侧 —— 次正规的 2 的幂需要一个非零的 fraction，走位模式就得做除法。

**`pow2_exact` 的域是 `[-1074, 1023]`，域外 `raise`**（2026-11-17 审计，BN-h）。原因有两条，
都和 `low_mask64` 的「容器极限」注释同源：精确重复折半的工作量是 `|k|` 次迭代，所以无界的
`k` 就是无界的循环（`pow2_exact(Int32::MAX)` 是 21 亿次乘法）；而出了这个区间，结果也不再是
`2^k` —— 它会饱和成 `0` 或 `Infinity`。两条事实用同一个 `raise` 说清，而不是返回一个没人要的数：

```
$ # 库级
pow2_exact(1024)  -> exponent 1024 out of range [-1074, 1023]
```

域内端点按位型断言（`1023` → `0x7FE0000000000000`、`-1074` → `0x1`），编解码器内部走的是
私有的 `pow2_doubling`（前置条件 `-1074 <= k <= 1023`，两个调用点的实参分别是 `-24` 与
`exponent - 25`，其中指数域按构造落在 `1..30`）。

**`big_slice` 的位窗是全函数，`big_splice` 的负宽度钉 0**（2026-11-17 审计，BN-o）。
两者都返回 `BigInt`、都没有 `raise` 通道，所以域必须被声明出来，而且**两个方向都要**。
`big_slice` 原先只答了一半：`width < 0` 给零，而负 `offset` 会走到 `BigInt::shr`，抛的是
core 的 `negative shift count` —— 因为签名不带 `raise`，调用方连 `try` 都接不住，进程直接终止。
现在三种空窗口统一给 `0`：负 `offset`、负 `width`、起点越过末尾。理由与 `width` 那一半原来
就写着的一样 —— 非负整数没有第 0 位以下的位，也没有末位以后的位。`big_splice` 的负 `width`
同理钉到最近的合法宽度 `0`，于是答案仍落在公式上（`from << 0 | to` = `from | to`，与
`width == 0` 连续），既不是反向移位，也不会终止进程。域内实参逐位不变（65536 项穷举、
568 条向量、五张表全部照旧）。

## 2. binary16 `src/binary16.mbt`

```moonbit
pub let binary16_patterns : Int = 65536
pub let binary16_exp_bits : Int = 5
pub let binary16_sig_bits : Int = 10
pub let binary16_bias : Int = 15

pub(all) struct Binary16 {
  sign : Int           // 原始符号位
  exponent : Int       // 原始 5 位指数域，0..31，**不是**减过 bias 的
  significand : Int    // 原始 10 位尾数域
  kind : FloatClass
} derive(Eq, Debug)

pub fn Binary16::decode(UInt16) -> Binary16     // 全 65536 输入无 panic
pub fn Binary16::encode(Binary16) -> UInt16     // 唯一编码器，故往返按构造成立
pub fn Binary16::bits(Binary16) -> UInt16
pub fn Binary16::to_f64(Binary16) -> Double     // 对每个位模式精确
pub fn of_f64(Double, RoundingMode) -> FloatConversion raise BitnumError

pub fn Binary16::is_special(Binary16) -> Bool
pub fn Binary16::is_quiet_nan(Binary16) -> Bool
pub fn Binary16::nan_payload(Binary16) -> Int
```

解码器**总是**报告存储的原始域，不把指数规范化。这是 `kind` 保持诚实的原因：
一次解码不会凭空造出一个正规化指数。

**手工构造的字段寄存器不做 datum 校验**（2026-11-21 审计）。`sign` / `exponent` /
`significand` 是公开字段，而 `encode` 没有 `raise` 通道，所以它**只**把字段 OR 起来
并保留低 16 位：不校验、不规范化，`kind` 完全不读（`kind` 是 `decode` 的结论，不是
输入）。声明的前置条件：`sign ∈ {0,1}`、`exponent` 0..31（bfloat16 0..255）、
`significand` 0..1023（bfloat16 0..127）。`src/encode_precondition_test.mbt` 把越界
结果钉成事实 —— 例如 `Binary16{sign:2, exponent:99, significand:5000}` 编成 `0x9F88`，
解码成普通的 `1/7/904`。这不改架构：二进制侧真正的 datum 通道是 `decode → encode`，
它对全部 65536 个模式成立；加一道 raise 只会为手工数据改掉整个编码器签名。

`of_f64` 的溢出规则（PLAN.md §2）：就近模式 → ±Inf；`TowardZero` → ±max。
`Towards...` 定向模式只有在方向指向远离零时才溢出到 Inf。

**下溢端对称（BN-B1，修复自 2026-11-10 审计）**：`|x| < 2^-35` 时（含**全部**
binary64 次正规数）舍入位移 ≥ 64 位，四种向内的情形落带符号的零，
`TowardPositive` 遇到正值、`TowardNegative` 遇到负值则落到**该符号的最小次正规数**
`0x0001` / `0x8001`（IEEE 754-2008 §4.3.3：非同值向外舍入即最小次正规数）。
五种模式一律标 `inexact`。分界正好在 `2^-35` / `2^-36` 之间，向量表两侧都钉住。

**NaN 的不对称（有测试锁定，不是遗漏）**：`decode → encode` 保留 10 位 payload；
`decode → to_f64 → of_f64` 不能，binary64 的 52 位 payload 塞不进 10 位，所以
`of_f64` 按 PLAN.md §2 产出规范安静 NaN `0x7E00`（保留符号）并标 `inexact`。
65536 个模式里只有 2 个（两个规范安静 NaN）是这条路径的不动点。

## 3. bfloat16 `src/bfloat16.mbt`

```moonbit
pub let bfloat16_patterns : Int = 65536
pub let bfloat16_exp_bits : Int = 8
pub let bfloat16_sig_bits : Int = 7
pub let bfloat16_bias : Int = 127

pub(all) struct BFloat16 { sign; exponent; significand; kind : FloatClass }

pub fn BFloat16::decode(UInt16) -> BFloat16
pub fn BFloat16::encode(BFloat16) -> UInt16
pub fn BFloat16::bits(BFloat16) -> UInt16
pub fn BFloat16::to_f32(BFloat16) -> Float        // 精确：尾数零扩展
pub fn BFloat16::to_f32_bits(BFloat16) -> UInt    // 同一个加宽结果，读成位模式（不经 Float 值）
pub fn BFloat16::to_f64(BFloat16) -> Double
pub fn bfloat16_to_f32_bits(UInt16) -> UInt       // to_f32_bits 的自由函数形式
pub fn f32_pattern(Float) -> UInt                 // 库自己的「值 → 位模式」读法
pub fn f32_pattern_keeps_signaling(Float) -> Bool // 该后端能否让 sNaN 仍是 sNaN

pub fn of_f32_truncate(Float) -> UInt16                          // 截断，丢弃低 16 位
pub fn of_f32_truncate_pattern(UInt) -> UInt16                   // 同上，输入是位模式
pub fn of_f32(Float, RoundingMode) -> FloatConversion            // 显式舍入
pub fn of_f32_pattern(UInt, RoundingMode) -> FloatConversion     // 同上，输入是位模式
pub fn of_f32_round(Float) -> FloatConversion                    // = of_f32(_, NearestEven)
pub fn bfloat16_of_f64(Double, RoundingMode) -> FloatConversion  // 一步到位：binary64 → bfloat16，不经 f32
pub fn truncate_round_differ(Float) -> Bool                     // 两者是否分歧
```

**`*_pattern` 入口存在的理由是「sNaN 在 js 后端过不了值」**（2026-11-30 工具链 1.0 审计，BN-p）。
js 上没有 f32，`Float` 先是一个 JS number。非 NaN 与 quiet NaN 过这条值路是精确的；
**signaling NaN 不是**：读回来是 `want`（原样、仍为 sNaN）还是 `want | 0x00400000`（静位置 1、
其余位不动），**取决于执行而不是位型**。实测（`moonc v1.0.0-rc1`，全部 65536 个 bfloat16 模式）：

| 模式类 | 数量 | wasm / wasm-gc | js |
|---|---|---|---|
| 非 NaN（±0 + subnormal + normal） | 65280 | 加宽后与模式逐位相等 | 同左（精确） |
| ±Infinity | 2 | 原样 | 原样 |
| quiet NaN（静位已为 1） | 128 | 原样 | 原样（精确） |
| signaling NaN（静位为 0） | 126 | 原样，仍是 sNaN | `want` 或 `want \| 0x00400000`，二者之一，**不保证是哪个** |

js 那一列的「不保证」是量出来的，不是猜的：同一位型 `0x7F81`，单独扫一遍得到 `0x7FC10000`
（十四遍都是 126/126 静默），跑整套测试时得到 `0x7FC10000` 而它的镜像 `0xFF81` 得到
`0xFF810000`（未静默）。同一位、不同答案，所以 js 值路对 sNaN 只承诺三件事：仍是 NaN、
符号位不变、7 位 payload 不变。**没有任何位型被移位、被丢 payload 或塌成裸的 `0x7FC00000`。**

同一处分裂在 `0.1.20261117` 上就有，1.0 没有引入它，只是把它暴露成 `bitnum` 唯一一个
**各后端结果不可互换**的格式。
修法不是把 js 的 NaN 语义硬掰回来（掰不回来），而是把**结论**和**位**分开：

* `to_f32_bits` / `bfloat16_to_f32_bits`：加宽结果作为位模式，全程整数，三后端逐位相等，
  也是 NaN payload 唯一的可观测入口（`is_nan` 对 quiet / signaling 都是 true，看不出差别）。
* `f32_pattern`：库自己的「值 → 位模式」读法，在 wasm 上就是 `reinterpret_as_uint`，在 js 上
  就是 JS number 的规范形态。任何经过 `Float` 值的路径都用它，这样范式统一。
* `of_f32*` / `of_f32_truncate*`：规约作用在**位模式**上，所以名字带 `_pattern` 的入口
  与后端无关；接收 `Float` 的入口先 `reinterpret_as_uint`（调用方的值本来就已经是某个 JS
  number 了，js 上再走一趟 `f32_pattern` 只会重复规范化）。

`src/bfloat16_test.mbt` 的穷举用例把三种后端各自的口径逐位钉住，并额外断言
`js_value_route_quiets_nans()`（该后端能否让 sNaN 仍是 sNaN）这个**测量事实**本身。

`of_f32_truncate` 与 `of_f32` 是**两个不同的函数**，不是同一个加了开关：
截断最多 2^-8 相对误差，就近舍入是一半。它们分别有名字，调用方不会误取。

截断对 NaN 的类保持：若 NaN 的 payload 全落在被丢弃的低 16 位，
截断会把 NaN 变成 Inf —— 那是截断唯一能改变数据类的地方，必须防止。
所以判定基于**源值**（`exp == 0xFF && mantissa != 0`），不是截断后的模式：
截断后的模式里 Inf 和 payload 耗尽的 NaN 都显示 `sig == 0`，分不开。

**两者对 signaling NaN 的 quiet 口径不同，这是有意的**（2026-11-17 审计，BN-l）：

| 入口 | 输入 binary32 sNaN（payload 落在高半） | 结果 |
|---|---|---|
| `of_f32` | `0x7F810000` | `0x7FC1` —— 置 quiet 位（IEEE 754-2008 §6.2：运算遇 sNaN 返回 quiet NaN，携带 payload；`inexact` 仍为 `false`，因为没有 payload 位被丢弃） |
| `of_f32_truncate` | `0x7F810000` | `0x7F81` —— quiet 位**不动**，结果仍是 signaling NaN |

`of_f32_truncate` 的契约就是「保留高 16 位、丢掉低 16 位」，名字里没有 quiet 化这一步，
替调用方做反而破坏它的语义；需要 quiet 的调用方拿 `of_f32`。两种结果的**类**都是 NaN，
差别只在 bf16 的 quiet 位（bit 6）。`src/bfloat16_test.mbt` 里
「truncation keeps a signaling NaN, rounding quiets it」把两条路径与
`truncate_round_differ` 的差异逐位钉住，既有穷举用例则数到 126 个被 quiet 化的 pattern。

**bfloat16 没有 binary64 直连入口，这是有意的**（BN-B12，补声明自 2026-11-10 审计）。
库只提供 binary32 → bfloat16（`of_f32` / `of_f32_truncate`），所以
`Double → bfloat16` 必然经过 `Double → Float` 这一步，而这一步是**平台转换**、
不在本包内。于是 CLI 的 `bits bfloat16` 是 `double → float → bf16` 的**双舍入**，
与 `double → bf16` 一次舍到 8 位有效数字在边界情形下可能不同。
`of_f32` 本身是单舍入且已被 5 种模式 × 向量表覆盖；双舍入只出现在 CLI 这条
由两段组成的路径上，属于已声明的简化（另见 docs/implementation.md §10），
不是未发现的缺陷。要用单舍入，调用方拿到的应该是 binary32 而非 binary64。

## 4. 十进制三元组 `src/decimal.mbt`

```moonbit
pub(all) enum DecimalKind { DFinite; DInfinity; DNan; DSignalingNan } derive(Eq, Debug)
pub fn DecimalKind::label(Self) -> String

pub(all) struct Decimal {
  negative : Bool
  coefficient : BigInt     // >= 0；符号独立
  exponent : Int
  kind : DecimalKind
} derive(Eq, Debug)

pub fn Decimal::make(Bool, BigInt, Int) -> Decimal raise BitnumError   // 拒绝负系数
pub fn Decimal::zero(Bool, Int) -> Decimal
pub fn Decimal::infinity(Bool) -> Decimal
pub fn Decimal::nan(Bool, BigInt) -> Decimal

pub fn Decimal::is_zero(Self) -> Bool
pub fn Decimal::is_nan(Self) -> Bool
pub fn Decimal::is_negative(Self) -> Bool     // 符号位，不是"小于零"
pub fn Decimal::digit_count(Self) -> Int
pub fn Decimal::adjusted_exponent(Self) -> Int64     // 需要 33 位，见下
pub fn Decimal::to_scientific_string(Self) -> String
pub fn Decimal::to_scientific_string_of_width(Self, Int) -> String raise BitnumError

pub fn parse_decimal(StringView) -> Decimal raise BitnumError
pub fn numerically_equal(Decimal, Decimal) -> Bool
```

`adjusted_exponent` 返回 `Int64`，不是 `Int`：它是 `exponent + digits - 1`，而
容器容纳任意 `Int32` 指数与最多 34 位系数，所以这个和需要 33 位。用 `Int`（32 位）
计算会把 `parse_decimal("10e2147483647")` 的调整指数 `2147483648` 绕成
`-2147483648`，于是它与 `1e-2147483648` 被判为「数值相等」，渲染成
`1.0E-2147483648`。格式自身的指数范围（90 / 369 / 6111）离这个边界很远，
所以任何只在格式域内取值的测试都看不见它。

变体名带 `D` 前缀（`DInfinity`、`DNan`）是因为它们和 `FloatClass` 的
`Infinity`/`Nan` 同包，不限定就是歧义。

`Decimal` **只承载精确三元组**：无 context、无 preferred exponent、无隐式舍入
（PLAN.md §4.1）。系数是 `BigInt`，因为 decimal128 有 34 位，窄化成 64 位会让格式无法实现。

`to_scientific_string` 是标准 §5.12.1 的 to-scientific-string：`exponent <= 0` 且
`adjusted >= -6` 用普通记数法，否则科学记数法。边界正好在 `-6`：
`-0.00000750`（adjusted -6）是普通形式，`-7.50E-7`（adjusted -7）是科学形式。
568 条向量的 `original_text` 列逐字符锁定这一点。

它**不带 `raise`**，以后也不该带：函数体全能量，唯一会报错的
`nan_payload_digits` 只被下面那个带宽度版本经过。这是既有公开 API，加上 `raise`
只会逼每个调用方包 `try`；`src/api_signature_test.mbt` 直接对
`pkg.generated.mbti` 断言这一行的签名，不靠代码文本。

`to_scientific_string_of_width` 是同一个渲染器，额外吃格式的系数续域宽度
（decimal32 20 位 / decimal64 50 / decimal128 110）。**只有 NaN 需要它**：
IEEE 754-2008 §3.5.2 把 payload 放在那个定宽续域里，§5.12.1 要求写成
`NaN<数字>`，而那串数字是把整个定宽字段按 10 位一组解 DPD 得到的。
所以 `#7C000000000049C5` 是 `NaN12345`（不是 `NaN`，也不是 `payload=18885`
那个续域整数）。`Decimal` 内部把 payload 存成续域**整数**——`encode_raw` 要原样
写回，位级往返靠的就是它——两种拼写因此分工：`describe_decimal` 的
`payload=` 行给位模式，`value=` 行走带宽度版本给标准数字串。不带宽度的旧入口
在非零 payload 时仍打 raw 整数（它没有宽度可猜），零 payload 两边一致。

**宽度参数只能是系数续域宽度，不是 `payload_bit_count`**（2026-11-29 审计）。

`payload_bit_count = (exp_cont - 1) + coef_cont` 是「信号位以下有多少位是 payload」，
是真实的量，但**不是渲染宽度**：渲染器把它的宽度按 10 位一组切成 DPD 三元组，而
`exp_cont - 1` 那些位落在字段上方，不属于任何一组。

CLI 的 `check` 曾把这个量当宽度传给同一个渲染器。NaN 走 `round-trip ok` 分支时也会打印
宽度感知的 `value` 行；另有 non-canonical 与 infinity 两个解释性分支：

```
$ bitnum check decimal32 7DFFFFFF
in    7DFFFFFF
out   7DFFFFFF
value NaN999999
result: round-trip ok
```

函数级的 `four_paths_agree_wbtest.mbt` 直接比对四个出口的渲染函数；CLI 侧的 NaN value 行也
锁在 `api_replay_wbtest.mbt`：

```
$ bitnum value decimal32 7DFFFFFF
sign=0  payload=33554431
kind=nan  value=NaN999999
```

判据是 `dsEncode.decTest` 的 `decs518 apply #7fffffff -> sNaN999999`：该模式 25 位
全 1（含字段上方 5 位），期望后缀仍只有**六个数字**，即两组。decimal64 / decimal128
的 `coef_cont` 是 10 的倍数，问题在它们身上不显形，但同一个传参错误会在字段上方
空余位被置位时把后缀拉长一组。现在四个出口统一走 `coef_cont_bits()`：
`src/signal_bit_boundary_test.mbt` 锁边界扫掠，
`cmd/bitnum/four_paths_agree_wbtest.mbt` 锁出口一致性。

**改名与弃用别名**（2026-11-29）。这个量的旧名是 `nan_payload_bits`，读起来像「渲染 payload
要用的宽度」，正是本轮缺陷的成因。新名 `payload_bit_count` 说的是它真正回答的问题：
「有多少位是 payload」。

```moonbit
pub fn DecimalFormat::payload_bit_count(Self) -> Int32   // 25 / 57 / 121
pub fn DecimalFormat::nan_payload_bits(Self) -> Int32    // deprecated，函数体就是转发
```

旧名保留为**转发别名**，外部调用方不必改代码：它的函数体只有一句
`self.payload_bit_count()`，`src/payload_bit_count_test.mbt` 用两条测试守住——
一是两个名字在三个格式上返回同一值，二是**别名函数体必须只有一条语句且必须是那次
转发**（按源码文本断言，因为「今天相同」挡不住明天有人把公式复制一份）。
两个名字都仍在 `pkg.generated.mbti` 里，`api_signature_test.mbt` 钉住签名行。

迁移：把 `f.nan_payload_bits()` 改成 `f.payload_bit_count()`；**不要**把这个值当作
`to_scientific_string_of_width` 的参数（那是 `f.coef_cont_bits()`）。

**一句可以背下来的口径**（2026-11-29 裁决后补写）：

| 量 | 函数 | decimal32 / 64 / 128 | 用途 |
|---|---|---|---|
| 渲染宽度 | `coef_cont_bits()` | **20 / 50 / 110** | `to_scientific_string_of_width` 的**唯一**合法参数 |
| payload 位数 | `payload_bit_count()` | **25 / 57 / 121** | 只回答「信号位以下有多少位是 payload」，**不能**传进渲染器 |

两者在 decimal32 上差 **20 vs 25** —— 那 5 位正是本轮 P1 的差：传错了就多切出一组
（`ceil(25/10) = 3` 而非 2），`7DFFFFFF` 于是印成 `NaN891999999`。判据不是「哪个名字
更顺眼」，而是 §3.5.2：payload 的**数字**在系数续域里，字段宽度是 20/50/110；
`exp_cont - 1` 那几位承载 payload 但不承载数字。这条区别在 decimal64 / decimal128 上
不显形（50、110 都是 10 的倍数），**只在 decimal32 上直接暴露**，所以最容易被
「在别的格式上试过没问题」骗过去。

`parse_decimal` **故意不接受** `NaN` / `Infinity`（那不是数字，由 wire 层从字段构造，
或由 `Decimal::infinity` / `Decimal::nan` 构造），也不接受十六进制、下划线、空白。
一个比文法更宽容的解析器会让调用方错误和解码器缺陷无法区分。

**`parse_decimal` 对任何 `String` 都是全函数**（2026-11-24 审计）：`get_char(i)` 对
**孤立代理项**答 `None`，而遍历原先在五个位置 `unwrap()` 它，于是
`bitnum bits decimal32 <U+D800>` 在 `raise` 签名后面 abort（native `-1073740791`，
wasm 是 `Option::unwrap[Char]` trap）。这是 §6 里 `from_hex` 那次修复的**镜像缺口**：
那次只修了一个入口，而 `bits` 走的是 `parse_decimal`，根本不经过 `from_hex`。
现在「缺字符」与「任何非数字字符」是同一件事 —— 引导位落 `no digits`，numeral 之后落
`junk after the number`，指数里落 `junk after the exponent`，不新增变体。
`src/parse_decimal_surrogate_test.mbt` 锁两件事：四个孤立代理项端点 × 每个槽位都是
拒绝；BMP 每个标量在首槽与次槽的归属（数字 / 符号 / 小数点 / 指数标记 / 垃圾）逐一
对得上 —— 任何回到 `unwrap()` 的写法都过不了这两道扫掠。

`numerically_equal` 比较数值而非三元组同一性：忽略尾随零填充（`1.0` 与 `1.00`
数值相等）；非零值的符号不同则不等，±0 按数值相等。标准把 `1.0` 和 `1.00`
当作不同三元组，本包也在 `Decimal` 中原样保留符号、系数和指数，所以派生的 `Eq`
与这个数值比较函数都存在，没有一个叫裸 `equal`。同号 Infinity 数值相等，公开手工
结构中无意义的 coefficient / exponent 不参与比较；NaN 仍按符号与 diagnostic payload
比较（2026-11-19 同族域复核）。

## 5. DPD `src/dpd.mbt`

```moonbit
pub let dpd_redundant_codes : Array[Int]      // 24 个，升序

pub fn dpd_encode3(Int, Int, Int) -> Int                       // 10 位；前置条件：每个数字 0..9
pub fn dpd_decode3(Int) -> (Int, Int, Int) raise BitnumError    // 域 0..1023，域外拒绝
pub fn dpd_decode3_checked(Int) -> (Int, Int, Int, Bool) raise BitnumError  // 第 4 项 = 是否冗余
pub fn dpd_is_canonical(Int) -> Bool raise BitnumError
pub fn dpd_triple_text(Int) -> String raise BitnumError         // "8,8,8"
```

**decode 侧显式检查十位域**（2026-11-17 审计）。方程读的是 `bits >> 9 .. bits >> 0`，
所以更宽的实参原先被**静默截成低 10 位**：`dpd_decode3(1024)` 答 `(0, 0, 0)` ——
这是关于 1024 低位的陈述，不是关于 DPD 码的；`dpd_triple_text(1024)` 因此说
`"0,0,0"`、`dpd_is_canonical(1024)` 说 `false`。API 写明的域是十位，替调用方发明
输入正是 PLAN.md §1.2 禁止的方向。全库没有内部调用依赖这个截断（wire 层的 code 来自
`big_slice(raw, shift, 10)`，值域按构造是 `0..1023`），所以掩码核心挪进私有
`dpd_decode10`（前置条件 `0 <= bits <= 1023`），四个公开入口先 `check_code` 再解码，
域外报 `DpdCodeOutOfRange(code)` / `DPD code 1024 is not a 10-bit code (0..1023)`。

`dpd_encode3` 保持**已声明的库级前置条件**（每个数字 `0..9`），与 2026-11-15 的裁定
一致：这次修的是同一份裁定里 decode 的那一半。

用 **Cowlishaw 布尔方程**，不是 1000 项查表（PLAN.md §4.2）。理由是可审计性：
方程能逐行对照标准表格，查表只能和另一张表对差。

**24 个冗余码被接受，不是错误**（PLAN.md §4.4）。10 位有 1024 种组合，只有 1000 是三元组的像。
标准把多出来的 24 个解码成固定的 8/9 序列，官方 `dectest` 的编码套件里每个格式正好有
24 条这样的用例。所以 `dpd_decode3` 接受它们；`dpd_encode3` 永远产生不了它们
（穷举 1000 个输入锁定了注入性）。

## 6. 线格式 `src/decimal_wire.mbt`

```moonbit
pub(all) enum DecimalFormat { Decimal32; Decimal64; Decimal128 } derive(Eq, Debug)

// 几何（编译器算出来的派生量，不是硬编码的第二份表）
pub fn DecimalFormat::bits(Self) -> Int
pub fn DecimalFormat::byte_width(Self) -> Int
pub fn DecimalFormat::exp_cont_bits(Self) -> Int
pub fn DecimalFormat::coef_cont_bits(Self) -> Int      // = bits - 1 - 5 - exp_cont
pub fn DecimalFormat::digits(Self) -> Int
pub fn DecimalFormat::bias(Self) -> Int
pub fn DecimalFormat::name(Self) -> String

// 指数范围
pub fn DecimalFormat::biased_exponent_field_max(Self) -> Int   // 2^(exp_cont+2)-1：域容量 255/1023/16383
pub fn DecimalFormat::biased_exponent_max(Self) -> Int         // Emax_top+bias：合法上限 191/767/12287
pub fn DecimalFormat::emax(Self) -> Int                        // 96 / 384 / 6144
pub fn DecimalFormat::emin(Self) -> Int                        // -95 / -383 / -6143
pub fn DecimalFormat::etin_y(Self) -> Int                      // -101 / -398 / -6176
pub fn DecimalFormat::emax_top(Self) -> Int                    // 90 / 369 / 6111
pub fn DecimalFormat::max_exponent_for(Self, BigInt) -> Int
pub fn DecimalFormat::payload_bit_count(Self) -> Int   // 2026-11-29 改名，见下
pub fn DecimalFormat::nan_payload_bits(Self) -> Int     // deprecated：转发到上一行
pub fn DecimalFormat::geometry_is_consistent(Self) -> Bool      // 自检，测试调用

// 编解码
pub(all) struct DecodedDecimal {
  value : Decimal
  redundant_groups : Int      // 有几个系数分组是非规范 DPD 码
} derive(Eq, Debug)

pub fn DecimalFormat::decode_raw(Self, BigInt) -> DecodedDecimal raise BitnumError
pub fn DecimalFormat::encode_raw(Self, Decimal) -> BigInt raise BitnumError
pub fn DecimalFormat::decode_bytes(Self, Bytes) -> DecodedDecimal raise BitnumError
pub fn DecimalFormat::encode_bytes(Self, Decimal) -> Bytes raise BitnumError
pub fn DecimalFormat::to_hex(Self, BigInt) -> String
pub fn DecimalFormat::from_hex(Self, String) -> BigInt raise BitnumError
pub fn DecimalFormat::hex_width(Self) -> Int
```

**`decode_raw` / `encode_raw` 的容器约定**：`raw` 是 BigInt，右对齐在低 `bits` 位。
高出的位置被**拒绝**，不截断。一个约定服务三种格式，不用三份位运算。

**超宽 `raw` 的单位是位，不是字节**（2026-11-17 审计，BN-p）。这条拒绝原先借
`TruncatedInput` —— 而那个变体的两个字段按 `error.mbt` 的定义是**字节**数，`describe()`
的整句是 `need N bytes, got M`。于是库对 decimal32 说「need **32 bytes**」，而它宽 4 字节；
`decode_raw` 的实参是位串，检查的也是位宽，读者拿到的却是一个字节数。这正是 BN-B5 从
两个指数变体上清掉的那种「一句话盖两个量」。现在它有独立的变体：

```
$ # 库级
decimal32.decode_raw(2^32)   -> wire pattern needs 33 bits, this format holds 32
```

`decode_bytes` / `from_hex` 继续用 `TruncatedInput`：那两个入口真的在数字节和十六进制字符
（`decode_bytes` 的 `needed` 是 `byte_width()`，`from_hex` 的是 `hex_width()`），单位没有
第二种读法。（2026-11-23：共享的 `describe()` 句改为单位中性的 `needed N, got M` ——
一个变体服务两个计数单位不同的入口，句子点名任何一个单位都是在向另一个说谎；
`from_hex` 的旧句 `need 16 bytes, got 15` 把一个 8 字节宽的 decimal64 说成 16 字节。
单位契约住在各自入口的文档与字段注释里，CLI 在边界翻译成 hex 术语。）

**负数 `raw` 是语义拒绝，不是字节数问题**（2026-11-17 审计）。线格式的位串是非负整数，
而修复前它借用 `TruncatedInput(width, -1)` 表达，读者看到的是
`need 32 bytes, got -1` —— 一个没人写过的字节数。按 BN-B9 的划分（看得懂但装不下 →
`InexactConversion` + 名词短语），现在报
`cannot represent a negative wire pattern (wire bits are non-negative) exactly`，
与负系数、负 NaN payload 同族。**刻意没有用 `CombinationInvalid`**：它的措辞是
`invalid combination field 0x…`，而负数 `raw` 没有组合字段，把 0x0 说成问题正是
BN-B5 清掉的那种「字段名与界不符」。

**`to_hex` 把 `raw` 夹紧到 `[0, 2^bits - 1]`**（2026-11-17 审计）。它返回 `String`，
没有报错的通道，所以域必须被声明出来：修复前负数拼成 `00000-1F`（一个带负号的十六进制
数）、超宽的数拼得比格式宽度还长 —— 两种拼写 `from_hex` 都不会读回。夹紧是
`low_mask64` 那条「容器极限」约定（下端钉 `0`、上端钉最宽模式），**不是接受**：
`decode_raw` / `decode_bytes` / `from_hex` 三个校验入口仍照旧拒绝同样的输入。

**`from_hex` 要求精确宽度**（BN-2/P2，修复自 2026-11-04 审计）：长度 ≠ `hex_width()`
一律 `TruncatedInput(width, got)`，**不补前导零**。理由：十六进制串是字节串的拼写，
每个字节由两个字符拼写；短一个字符就是短一个半字节，已经不是完整的字节串拼写。

```
A2300000000003D    (15 位，漏掉末位)  -> 拒绝，不解读为 0A2300000000003D
A2300000000003D0   (16 位，正确)      -> 正常解析
```

修复前只拒「比格式宽」，于是漏一位的输入被右对齐成完全不同的数、退出 0 —— 而
`decode_bytes` 对短 buffer 早就报 `TruncatedInput`，同一个错误形态在两个入口不一致。
补零会让上面那个手误变成「有意义」，正是 PLAN.md §1.2 禁止的静默修正。

**`from_hex` 对任何 `String` 都是全函数**（2026-11-23 审计）。`get_char(i)` 对**孤立
代理项**（没有配对的半个代理对）答 `None`，而遍历原先 `unwrap()` 它：一个只能用
`Int::unsafe_to_char` 构造的 8 位串让进程在 `raise` 签名后面 abort（wasm 是
`Option::unwrap[Char]` trap，native CLI 以 `-1073740791` 退出）。规范 UTF-16 文本永远
不含孤立代理项，所以 11-21 的 BMP 扫掠证明的可达集合一直是干净的 —— 但「文本不可达」
不等于「构造不出来」，`from_hex` 是 `pub` 且收 `String`。现在缺字符与非 hex 字符是
同一个拒绝 `UnparsableInput(text, "non-hex character")`，与 CLI 的 `hex_digit`
（2026-11-17）同形，不新增变体；`src/hex_surrogate_test.mbt` 把三个宽度 × 每个位置 ×
四个孤立代理项端点全部锁成「拒绝」。

**`decode_bytes` 现在同样要求精确宽度**（BN-B13，2026-11-11 审计）：修复前它只判
`got < needed`，9 字节的 buffer 会被当成 decimal64 —— 前 8 字节解出一个值，尾部
垃圾无声丢弃。这与 `from_hex` 对超长串的处理正好相反，而两个入口处理的本来就是
同一份输入。现在两边都报 `TruncatedInput(width, got)`：**多出来的字节不是填充**，
和漏一个字节一样，都是「这不是一个 decimal64」。

CLI 层把 `TruncatedInput` 翻译成十六进制术语：`decimal64 is 16 hex digits, got 15`。
库的共享句单位中性（`needed 16, got 15`；`decode_bytes` 数字节、`from_hex` 数 hex
字符，各自文档声明单位），CLI 的按 hex 字符计 —— 在边界翻译，两边都不说错单位。

**错误回显是可打印文本**（2026-11-24 审计，关闭 11-23 记为遗留的那条；2026-11-27
收紧到「一行」）：`cannot parse
'<text>': …`、`non-hex character in '<text>'`、`not a number: '<text>'`、`unknown format
'<name>'` 与三条 binary16/bfloat16 的 `note:` 都把调用方文本原样交给运行时打印层，而含
孤立代理项的串编码不成 UTF-8 —— wasm 测试后端在 `moonbit.fprintln` 处 `unreachable`，
native 整行不输出（退出码仍对，只是那句话丢了）。现在这些回显统一走 §8 的
`printable_text`：**任何不打印的码元都写成 `\u{…}`**（`Cc`；**`Cf` 整类**，含 bidi 嵌入 /
覆盖与四个隔离符 `U+2066..U+2069`；`Zl` / `Zp`；BMP 变体选择符 `U+FE00..U+FE0F`；标签
字符；`U+FFFD` 本身；以及解不出字符的孤立代理项 —— 后者以前折成
U+FFFD，现在具名，读者能看到是哪个码元被拒。BMP 之上的码点写满它自己那几位十六进制：
`U+E0041` 是 `\u{E0041}`，不是 `\u{0041}` —— 后者是字母 `A`，指向一个**别的**字符。
2026-11-29 补的是集合与位数两处：集合当时写了 `U+2066 || U+2069`，即用两个端点冒充
四元块，于是 `RLI`/`FSI` 原样漏出，而文档早就写着 `Cf`；`U+E0001` 同理，标签块从
`U+E0020` 起算了），错误**字段**仍逐字节保留原文本（定位
那个码元要靠它），合法的可打印字符（emoji、CJK 扩展汉字、空格）照原样通过 —— 它*是*
一个字符。理由是拒绝语是行导向输出：`U+000D U+000A` 曾把 `bitnum: cannot parse '1`
和 `2': junk after the number` 分成两行，调用方数据于是能伪造一行 `bitnum:` 判定；
`U+001B` 则在终端里真的被执行。ASCII 输入（含 CR/LF 之外的空白）上的措辞逐字节不变
（全部 48 条文档示例重放一致）。`src/printable_text_test.mbt` 与
`src/error_line_test.mbt` 锁转义面与「一句话一行」，
`src/error_echo_test.mbt` 锁「消息里没有一个码元解不出字符」，
`cmd/bitnum/parse_surrogate_wbtest.mbt` 锁 CLI 退出码落在 `0/1/2`。

**两个指数上限同时生效，取小者** —— 这是全项目最容易搞错的一处：

| 上限 | 依据 | 效果 |
|---|---|---|
| `adjusted <= Emax` | 标准：调整指数不得超过 Emax | 七位系数在 `99...9` 时指数 ≤ 90 |
| `exp_top <= 2` | 组合字段 `00/01/10` 只有 2 位；`11` 分支里 `exp_top == 3` 会撞 `11110`/`11111`（Inf/NaN） | 指数 ≤ `Emax_top` = 90 / 369 / 6111 |

两者在满精度处**恰好重合**（`Emax - (p-1) == Emax_top`），这就是格式自洽的地方：
要够到 `Emax` 必须有 p 位有效数字，而那 p 位已经把指数压到组合字段放得下的位置。
低于满精度时组合字段上限赢 —— 所以 `dectest` 把 `0e+10000` 钳到
`0E+90 / 0E+369 / 0E+6111`，而不是钳到 `Emax`。

**系数宽度先于「按位数收紧的指数上限」判定**（D4，修复自 2026-11-13 审计）。
两个障碍彼此独立，但只有一个是「装不下」的真正原因：系数比容器宽时任何指数都
救不了它，而派生的上限 `Emax - (nd - 1)` 会随位数一路下沉 —— 199 位时是 `-102`，
比 `Etiny` 还低，于是修复前报出的是**倒挂的**区间：

```
exponent 0 out of range [-101, -102]          # 修复前：区间为空，且在怪指数
coefficient has 199 decimal digits, this format holds 7   # 修复后
```

偏置指数域那道门（`ExponentOutOfRange`）仍在最前面：偏置值连字段都放不下时，那才是
第一个该说的事实。它的上界是**字段容量** `2^(exp_cont+2)-1`（255/1023/16383），不是
`Emax+bias` —— 后者是 `Emax` 自己的偏置编码，没有任何有限 datum 能达到（见
implementation.md §1），拿它当界就是在报一个不存在的合法区间。字段放得下的偏置值
（如 97 → 198）交给下一道门，由它印出真指数 `exponent 97 out of range [-101, 90]`。

**NaN 布局是二进制直觉的反面**。NaN 时组合字段是 `11111`，其下一位是 **signaling 标志**
（`0` = quiet），再往下才是诊断 payload。`ddEncode.decTest` 直接钉死：

```
0x7c00000000000000 -> NaN       （signaling 位为 0）
0x7e00000000000000 -> sNaN      （signaling 位为 1）
```

二进制格式里安静位是**置位**的那个，照类比推出一个"看起来对"的 payload 在这里是错的。

**Infinity 是 `11110` 开头的整个族**，不是只有 `0x78`。`dsEncode.decTest` 里
`0x78 / 0x79 / 0x7a / 0x7b` 全是 Infinity，因为组合字段为 `11110` 时指数续域被忽略。
只认 `0x78` 的解码器会拒掉合法编码，而纯有限值的往返测试发现不了这个。注意
`examples/vectors-decimal.tsv` 的 568 行**全是有限值**（没有 `11110` / `11111` 行），
所以这一类性质由 `decimal_wire_test.mbt` 的手写用例锁定，依据见 README
「向量表覆盖什么、不覆盖什么」。

**`encode_raw` 的 datum 门在四条分支之前**（2026-11-17 审计）。`Decimal` 的四个字段公开，
所以 `encode_raw` 的参数是**调用方手造的数据**，不是构造器归一化过的值：`coefficient >= 0`
这条不变式原先只在两处各守一次（`Decimal::make`、NaN 专属的 payload 检查），而
`DFinite` 分支从不复查。手造一个负系数因此能一路走到 `digit_at`，那里 `'-'` 读作 `-3`，
最后写出一个「看起来合法」的无关位模式 —— 静默错值，不是拒绝。

现在这道门收敛成 `encode_raw` 入口的**一处** `check_datum`，四种 kind 共用：

| kind | 负系数报什么 | 依据 |
|---|---|---|
| `DFinite` / `DInfinity` | `cannot represent a negative coefficient (the sign lives in \`negative\`) exactly` | 与 `Decimal::make` 同一句 |
| `DNan` / `DSignalingNan` | `cannot represent a negative NaN payload (payloads are non-negative) exactly` | 沿用原措辞，字段确实叫 payload |

payload 宽度那道门保持原变体与原数字（`NaN payload needs 26 bits, container holds 25`），
且符号判定在宽度判定之前，两者不会互相遮蔽。合法 datum 的编码逐位不变。

## 7. 渲染 `src/format.mbt`

```moonbit
pub fn describe_binary16(UInt16) -> String
pub fn describe_bfloat16(UInt16) -> String
pub fn describe_decimal(DecimalFormat, BigInt) -> String raise BitnumError
pub fn format_double(Double) -> String
pub fn binary16_value_text(UInt16) -> String
pub fn bfloat16_value_text(UInt16) -> String
pub fn pad_left(String, Int) -> String
pub fn pad_right(String, Int) -> String
```

这一层只服务诊断：编解码器不依赖它，任何往返声明也不建立在它上面（PLAN.md §0）。
它存在的理由是让 `bitnum value` 能打印**为什么**一个模式是这个值，而不只是那个数。

`describe_binary16` 与 `describe_bfloat16` 的注释集**逐项镜像**（`(-0)` / `(0)` /
`(±infinity)` / 最小次正规 / `2^k`），且两个格式的 value 行对 sign=1 的 NaN 都渲染
`-NaN` —— 十进制侧对同一语义渲染 `-NaN` / `-sNaN`，五种格式的 `value` 输出口径
一致（2026-11-15 统一，`src/describe_render_test.mbt` 锁定）。value 文本来自
`format_double`，而 `Double::to_string` 对 -0.0 渲染 `0`、对 NaN 无符号，所以两个
符号都由解码出的字段在 value 行单独补（`signed_value_text`）。

**负零的 value token 也是 `-0`**（2026-11-17 审计）。上一段那句「口径一致」原先只对
NaN 成立：二进制侧打 `value=0`、把符号完全交给 `(-0)` 注释，而十进制侧打 `value=-0`
—— 同一个 `value` 字段两种拼写。现在 `-0` 与 `-NaN` 一样由字段补符号，
`bitnum value binary16 8000` 打 `kind=finite  value=-0   (-0)`，与
`bitnum value decimal32 A2500000` 的 `value=-0` 同口径。`(-0)` 注释保留，与
`(0)` / `(±infinity)` 对称，只是不再独自承担保真的责任；`table` 的 value 列随之
从 `0` 变成 `-0`，与十进制表对齐。公开的
`binary16_value_text` / `bfloat16_value_text` 走同一条 sign-aware 路径，
所以 `table` 列与 `describe_*` 行不会分叉（2026-11-16 补齐镜像缺口，2026-11-17
补齐零的镜像）。

`describe_decimal` 对 Infinity 只打印 sign 和 value；Infinity 没有诊断 payload。
只有 NaN / sNaN 的第一行打印 `payload=…`，非规范 DPD 的附注规则不变。

**Infinity 族被忽略的位会在 value 行末尾点名**（2026-11-17 审计）。组合字段是 `11110`
时其下 `bits - 6` 位不承载值，`check` 早已长篇解释这件事，而 `value` 对 `7BFFFFFF` 与
`78000000` 打印的两行**逐字相同** —— 读者只能自己发现 26 位消失了。现在尾数位非零时补一条
与 `check` 同族的括号附注（value token 不变：Infinity 就是 Infinity）：

```
$ bitnum value decimal32 7BFFFFFF
sign=0
kind=infinity  value=Infinity   (mantissa bits set: 0x3FFFFFF, not part of the value; see check)
```

规范形式（`78000000`）没有任何附注，非规范 DPD 的附注规则也不受影响。

## 8. 错误 `src/error.mbt`

```moonbit
pub(all) suberror BitnumError {
  DpdRedundantCodeAccepted(UInt, String)    // 哪个码、解成什么
  CombinationInvalid(UInt)
  CoefficientTooLarge(Int, Int)             // 位数, 容器可容位数
  ExponentOutOfRange(Int, Int, Int)         // 偏置指数域：值, min, max
  UnbiasedExponentOutOfRange(Int64, Int64, Int64)  // 真指数：值, min, max
  InexactConversion(String)                 // 语义类：源→目标描述
  UnparsableInput(String, String)           // 词法类：原文本, 拒绝原因
  TruncatedInput(Int, Int)                  // 需要, 实际（字节数）
  WirePatternTooWide(Int, Int)              // 位串位宽, 格式位宽（2026-11-17 追加）
  NanPayloadTooLarge(Int, Int)              // payload 位宽, 容器容量
  DpdDigitGroupMisaligned(Int)              // 分组长度不是 3 的倍数
  DpdCodeOutOfRange(Int)                    // DPD 码不在 0..1023（2026-11-17 追加）
} derive(Debug)

pub fn BitnumError::describe(Self) -> String   // CLI 用的措辞，库和 CLI 不会漂移
pub fn printable_text(String) -> String        // 不打印的码元 → \u{XXXX}（回显用）
```

**`check` 的 `value` 行用格式自己的宽度**（2026-11-27，BN-19-2；2026-11-29 修正宽度）：
`check` 报告里那行人读的 `value` 走 `to_scientific_string_of_width(f.coef_cont_bits())`，
不是无宽度的 `to_scientific_string`。`check` 手里有 `f`，无宽度那个入口按契约只能印裸
`NaN`，于是「说明往返了什么」的那一行曾经是唯一不说明 payload 的一行 —— 与 BN-18-1
同族，只是落在另一条渲染路径上（`cmd/bitnum/check_nan_value_wbtest.mbt`）。

宽度必须是**系数续域**宽度，不是 `payload_bit_count`：后者多出的 `exp_cont - 1` 位会
凑出第三组，`7DFFFFFF` 于是印成 `NaN891999999`（见 §5.12.1 那段）。

`printable_text` 是 `describe()` 与 CLI 共用的**唯一**一处回显修复（2026-11-24 审计，
2026-11-27 收紧）：一个 `String` 可以装不构成字符的码元（孤立代理项），而消息最终要被
运行时编码成 UTF-8；它也可以装**是**字符却不让读者看见的字符（CR/LF、ESC、双向覆盖）。
它逐码元走，两种情况都写成 `\u{…}`：解不出字符的位置写它自己的码元（`\u{D800}`，
不再折成 U+FFFD —— 具名才能定位），`Cc`/`Cf`/`Zl`/`Zp` 与 `U+FFFD` 也是如此（`Cf` 是
整类，180 个码点，不是抽样：`src/printable_text_test.mbt` 逐点走并同时检查每块的两侧
边界 —— 2026-11-29 之前 `U+2067`/`U+2068` 与 `U+E0001` 原样漏出）；其余照写
（BMP 之上的标量占两个码元，走两格，不把低位那格当空洞；被转义时则写满它自己的位数）。
错误自己的
`UnparsableInput` 字段不动 —— 想定位那个码元的调用方需要原文；只有渲染被修好。
这样任何后端打印任何消息都不会 trap，而且这句拒绝语**恒为一行**。

每条都携带**足够定位的信息**（哪个码、哪个范围、需要多少字节），不是一句话。
`DpdDigitGroupMisaligned` 与 `DpdCodeOutOfRange` 都是对 PLAN.md §5 的追加，与 copybook 的
`RecordRemainder` 同类 —— 属于补充而非签名变更。当前编解码路径不会抛出
`DpdRedundantCodeAccepted` / `CombinationInvalid` / `DpdDigitGroupMisaligned`：
冗余 DPD 通过 `DecodedDecimal::redundant_groups` 报告，32 种组合字段均有定义，
线格式内部也没有独立的数字缓冲区入口。它们是公开错误词汇，不应被算作
「当前实现可达且已有回归」的分支。

`DpdCodeOutOfRange` 相反：**它是可达的**，由四个公开 DPD 入口在实参不在 `0..1023` 时抛出
（2026-11-17 审计，见 §5）。这正是它与 `DpdDigitGroupMisaligned` 的区别 —— 后者是词汇，
前者是当前实现真的会说的话。

`WirePatternTooWide` 同样**可达**：`decode_raw` 在 `raw >= 2^bits` 时抛出（见 §6），
措辞是 `wire pattern needs 33 bits, this format holds 32`。它从 `TruncatedInput` 里分出来，
理由是同一句话不能既是字节数又是位宽 —— 与下面两个指数变体的划分同一个道理。

**两个指数变体不是重复**（BN-B5，修复自 2026-11-10 审计）。编码器守两道独立的门：

| 变体 | 检查的是什么 | 措辞 |
|---|---|---|
| `ExponentOutOfRange` | **偏置**值能否装进字段 `[0, 2^(exp_cont+2)-1]` = `[0, 255/1023/16383]` | `biased exponent 256 out of range [0, 255]` |
| `UnbiasedExponentOutOfRange` | **真**指数 `[Etiny, Emax_top]`（按位数收紧） | `exponent 96 out of range [-101, 90]` |

`ExponentOutOfRange` 的上界是**字段容量**，不是 `Emax+bias`（197/782/12320）——
后者没有任何有限 datum 能达到（要它就得 `exp_top == 3`，那个槽位是 Infinity/NaN），
把它印成"合法上限"会让 192..197 这一段（字段装得下、却没有任何 datum 能到）看起来合法。字段门只回答"装得下吗"；
装得下之后由 `max_exponent_for` 那道门按位数收紧，并在越界时印**真指数**。
（2026-11-21 审计：字段门原先用 `Emax+bias` 当上界，`biased max` 也被叫成"合法上限"。）

共用一句 `biased exponent …` 会让第二道门印出 `biased exponent 96 out of range
[-101, 90]` —— 一个不是偏置指数的数，配一组真指数的界，读者无法判断到底哪个量越界。
`UnbiasedExponentOutOfRange` 的字段是 `Int64`：`parse_decimal` 的代数和可以合法超出
`Int32`（`0.01e-2147483647` 要的是 `-2147483649`），把报告窄化回 `Int32` 会把真指数
回绕成另一个看起来正常的数（BN-B3）。

**幅度连 `Int64` 都装不下时，这条路径报告饱和值**（2026-11-12 审计，C1）：
`1e99999999999999999999999999` 这类输入的指数位串本身超界，`digits_to_int64` 的
守卫不再报「已扫描前缀 + 界 `[0, 2147483647]`」，而是报告
`Int64::MAX`（正号）或 `Int64::MIN`（负号）—— **符号与输入一致**、界固定为容器的
真实界 `[-2147483648, 2147483647]`：

```
exponent 9223372036854775807 out of range [-2147483648, 2147483647]     # 1e999…
exponent -9223372036854775808 out of range [-2147483648, 2147483647]    # 1e-999…
```

饱和是「程度」的诚实表达（输入远超容器），也不会由回绕铸出一个数。旧措辞既没说
容器界，锁它的用例又只断言「消息里没有减号」—— 一个代理断言，它同时禁掉了负数
下界（`[-2147483648, …]`），属于用代理测真意图。

**两半的求和同样是 checked 的**（2026-11-17 审计）。`digits_to_int64` 的界在 BN-B3 从
`Int32` 放宽到了 `Int64`，于是 `parse_decimal` 里 `-小数位数 + 显式指数` 的 `Int64` 求和
**会**离开 `Int64`：修复前那句「两个操作数都在 `Int32` 内，所以 `Int64` 求和不会溢出」
已经失效，求和在两个以上小数位时绕回，报出的指数**符号与输入相反**：

```
0.12e-9223372036854775807   # 修复前：exponent  9223372036854775807（正号，假的）
                            # 修复后：exponent -9223372036854775808（输入符号 + 饱和端点）
```

只有负方向会溢出（小数位只做减法、`signed <= Int64::MAX`），所以一处 guard 覆盖；
精确和低于 `Int64::MIN` 时按**输入符号**饱和到该端点 —— 与上一段 `digits_to_int64` 的
约定一致，也正是绕回做不到的那件事。

**词法拒绝与语义拒绝是两句话**（BN-B9，修复自 2026-11-10 审计）：

| 变体 | 用在 | 措辞 |
|---|---|---|
| `UnparsableInput` | 语法读不出来的文本（`nan`、`1.2.3`、`+`）与非 hex 字符 | `cannot parse '1.2.3': more than one decimal point` |
| `InexactConversion` | 值看得懂、容器装不下（负系数等） | `cannot represent … exactly` |

两者原先共用 `cannot represent … exactly` 外壳，于是语法错误被说成「没能精确表示」，
得到 `cannot represent no digits in nan exactly`、`cannot represent more than one
decimal point: 1.2.3 exactly` 这类既不成立也读不通的句子。`UnparsableInput` 的第二个
字段是拒绝原因（`no digits` / `sign with no digits` / …），整句由 `describe()` 组织，
所以没有任何片段需要充当某个句子的语法成分。指数尾部进一步区分有无实际的符号：
`1e` 报 `exponent with no digits`，只有 `1e+` / `1e-` 才报
`exponent sign with no digits`（2026-11-16）。

**语义分支的两条 payload 也必须是名词短语**（2026-11-15 审计）：负系数与负 NaN
payload 都是「看得懂但装不下」，走 `InexactConversion`，payload 由外壳补全成整句：

```
cannot represent a negative coefficient (the sign lives in `negative`) exactly
cannot represent a negative NaN payload (payloads are non-negative) exactly
```

修复前前者把完整句子当 payload（"… the sign of a Decimal lives in `negative`
exactly"，句尾被外壳拼上 exactly），后者走 `NanPayloadTooLarge(-1, cap)` 报
"needs -1 bits" —— 把哨兵值喂给了按位数措辞的变体。宽度越界的 payload 保持
原变体与原数字（`NaN payload needs 26 bits, container holds 25`）。

## 9. CLI `cmd/bitnum/main.mbt`

```
bitnum value <format> <hexbytes>    # 字节 → 字段分解 + 数值
bitnum bits  <format> <value>       # 人类表达式 → 十六进制字节
bitnum table <format>               # 边界值表
bitnum check <format> <hexbytes>    # 往返校验
```

`format ∈ {binary16, bfloat16, decimal32, decimal64, decimal128}`
退出码：0 成功 / 1 数据错误 / 2 用法错误。

`bits` 对二进制格式走**最近偶数舍入**，并在结果被舍入时向 stderr 打一条说明
（stdout 保持干净，可管道）。十进制侧不舍入：`1.23` 精确编码成系数 123、指数 -2。

**`bits` 的非法字面量必须报错**（BN-1/P1，修复自 2026-11-04 审计）：

| 输入 | exit | stderr | 说明 |
|---|---|---|---|
| 语法错（`xyz`、`1.2.3`、`1e`、空串） | **1** | `bitnum: not a number: '<原文本>'` | 数据错误，与 `decimal` 分支口径一致；绝不静默换成 `+0`（PLAN.md §1.2） |
| 溢出（`1e999`、`1e309`） | **0** | `bitnum: note: '<原文本>' is too large for binary64; rounded to infinity (inexact)` | IEEE 754 §7.4：就近舍入溢出到 ±Inf，故 stdout 给 `7C00`/`FC00`（bfloat16 是 `7F80`/`FF80`） |
| bfloat16 二级溢出（`1e39`、`3.5e38`） | **0** | `bitnum: note: '<原文本>' is too large for binary32; rounded to infinity (inexact)` | bfloat16 是 binary32 的高半，`Double → Float` 先溢出；那一步在 `of_f32` 的 `inexact` 之外（f32 无穷转 bf16 无穷是精确的），所以单独判定（BN-B4） |
| bfloat16 二级下溢（`1e-46`、`1e-320`） | **0** | `bitnum: note: '<原文本>' is too small for binary32; rounded to zero (inexact)` | 同一处两次窄化的**另一端**：`Double → Float` 把非零字面量舍成 0，`of_f32` 收到的是精确零、`inexact` 为 false，于是修复前 `0000`、exit 0、stderr 空，与 `bits bfloat16 0` 完全一样（D3，2026-11-13 审计，对称于 BN-B4） |
| 低于 binary64 的非零字面量（`1e-999`） | **0** | `bitnum: note: '<原文本>' is too small for binary64; rounded to zero (inexact)` | 舍入发生在 `parse_double` 内部，编解码器收到的已经是精确的零，旗标无从报告（BN-B10） |

区分这两种是修复的核心：`strconv.parse_double` 对二者都 raise `Failure`，但
`"value out of range"` 是**合法的数**、`"invalid syntax"` 是**不是数**。把两者一并折成
`+0` 会同时违反 PLAN.md §1.2（静默修正）和 §1.3（不猜）。溢出值沿用原字面量的符号，
从文本首字符读，因为此时没有已解析的值可读。

**bfloat16 的说明有两种**（BN-B4，修复自 2026-11-10 审计）：它是唯一经过
`double → float → bf16` 两次窄化的格式，而且第一次窄化的溢出对编解码器不可见 ——
f32 的无穷转成 bf16 的无穷是**精确**的，`of_f32.inexact` 因此为 `false`。
修复前 `1e39` 输出 `7F80`、stderr 空、exit 0，与 `1e999` 的完整说明不一致。
现在按第一次窄化的**实际结果**判定（不是按量级阈值：就近舍入会把略高于
`0x7F7FFFFF` 的值仍舍回它，阈值比较在那个点上是错的），说明中写
`binary32` 而不是 `binary64`，因为越界的是第二级容器。`inf` / `nan` 不走这条说明。

同一处窄化的**下溢端**同样可见（D3，修复自 2026-11-13 审计）：`Float::from_double`
把 `1e-46` 舍成 `0.0` 之后，`of_f32` 收到的是精确零、`inexact` 为 `false`，
修复前输出 `0000`、exit 0、stderr 空 —— 与 `bits bfloat16 0` 逐字节相同，而
`bits binary16 1e-46` 对同一个字面量会给 `rounded (inexact)`。判据同样落在
「第一次窄化实际产生了什么」上：非零字面量 + 窄化结果为 ±0。符号照旧保真
（`-1e-46` → `8000`），`1e-999` 那种在 binary64 就已经舍成零的仍走
`too small for binary64`（判定在更早的解析阶段，措辞按那一级写）。

**两条 `bits` 路径的词法来源不同，接受集也不同**（BN-B11，补全自 2026-11-10 审计）。
这不是疏漏，是两套真实存在的记法：

| | 二进制格式（`binary16` / `bfloat16`） | 十进制格式（`decimal32/64/128`） |
|---|---|---|
| 词法来源 | core `strconv.parse_double` + 几个特殊值拼写 | 本包的 `parse_decimal`（IEEE 754 §5.12 的 *to-number* 形式） |
| 特殊值 | ✅ `nan` / `inf` 族（见下） | ❌ 一律拒绝：`NaN` / `Infinity` 不是数字，由 wire 层从字段构造 |
| 数字分隔符 `_` | ✅ `1_000`、`1_0e1`、`000_1`、`1e1_0` | ❌ `1_000` → `cannot parse '1_000': junk after the number` |
| 大小写 | ✅ 不敏感：`NAN`、`Inf`、`INFINITY`、`InFiNiTy` | n/a（不认特殊值） |
| 前导 `+` / 裸 `.5` / `5.` | ✅ `.5`、`5.`、`+.5`、`-.5`、`00012` | ✅ 同样接受（`0.5` 记法一致） |
| 十六进制 / 空白 / 逗号 | ❌ `0x10`、`0X10`、`  1.0`、`1.0 `、`1,000` | ❌ 同样拒绝 |

二进制侧实际接受的**特殊值拼写全集**（大小写不敏感，可带正负号）：

```
nan  NaN  NAN  +nan  -nan      -> 规范安静 NaN（binary16 0x7E00 / bfloat16 0x7FC0）
inf  Inf  INF  infinity  Infinity  INFINITY   -> 同符号的无穷
```

带 `+` / `-` 前缀都接受（`+inf`、`-Infinity`、`-nan`）。**不接受** `nan(payload)`、
`snan`、`infi` 这类扩展拼写 —— 它们不是数字，按语法错退出 1。
`nan` 转 binary16 会带 `rounded (inexact)` 说明，因为 binary16 装不下 binary64 的
payload；`inf` / `Infinity` 精确，无说明。

注意 `-nan` 的**符号会被丢掉**（得 `0x7E00` 而非 `0xFE00`）：符号前缀由 CLI 交给
core 的 `parse_double`，而它在解析时就丢弃了 NaN 的符号位。这是当前实测行为，
`lexical_wbtest.mbt` 按现状锁定；`±Infinity` 不受影响（符号自己解析）。
bfloat16 同理（`-nan` 得 `7FC0` 而非 `FFC0`），因为两条路径共用同一个读取器。

该接受集由 `cmd/bitnum/lexical_wbtest.mbt` 逐条锁定（接受 / 拒绝各一组断言），
防止任一侧词法器改动后文档再次飘移。

**下溢端与上溢端对称**（BN-B10，修复自 2026-11-10 审计）：`1e-999` 量级低于 binary64
的最小次正规数（`5e-324`），因此**解析阶段**就舍成零，编解码器拿到的已是精确零 ——
`inexact` 旗标此时无话可说，修复前它输出 `0000`、exit 0、stderr 空，与 `bits binary16 0`
完全一样。现在按字面量判定：**含非零数字**的字面量补
`'<原文本>' is too small for binary64; rounded to zero (inexact)`；真正表示零的
（`0`、`0.0`、`-0`、`+0`、`0e-999`）保持静默，因为它们的零是精确的。
`1e-320` 这类可表示的 binary64 次正规数仍走 `rounded (inexact)` —— 两个下溢诊断
发生的位置不同，措辞也不同。

`check` 在非规范 DPD 输入上退出 1 —— 那是**合法但无规范形式**的输入，
编码器的值域天然排除那 24 个码。它被单独说明，而不是折进"静默通过"。

**Infinity 族也单独说明**（BN-B2，修复自 2026-11-10 审计）：`check decimal32 79000000`
（以及 `7A` / `7B`、decimal64 的 `7880000000000000`、decimal128 同族）解码合法、
值仍是 Infinity，但重编码只写规范形式 `0x78`，所以字节不同。这不是缺陷 ——
组合字段为 `11110` 时其下各位不承载值（API.md §6 正是靠这一点接受这个族），
编码器写回无关位没有定义的结果。`check` 因此给出 `result: infinity family — …`
并**保持退出码 1**（契约仍是「字节恒等」，这一点没变），再打印 `value` 行确认
数值确实往返。PLAN.md §1.1 的字节恒等约束同步豁免这一族。