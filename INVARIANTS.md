# INVARIANTS

Rules this code relies on but never wrote down. Each one is either **proved** over a
closed bounded domain or **refuted** with a counterexample that is now a test.

Every statement here has a locking test in `src/invariants_test.mbt` (ids match).
The proofs are exhaustive where the domain is small enough to be exhaustive; where it
is not, the family is named and its size given, and the reason that family is the
right one is stated.

Measured on `moon 0.1.20261126` / `moonc v1.0.0-rc1`, `--target wasm`.

---

## INV-1 — binary16 `decode → encode` is the identity on all 65,536 patterns

**Statement.** For every `p` in `0..0xFFFF`, `Binary16::decode(p).encode() == p`.

**Why needed.** `Binary16::encode` is documented as "the only encoder", and
`check` compares a pattern against `encode(decode(p))` to decide `round-trip ok`. If
the pair were not the identity, `check` would report a mismatch for a pattern the user
typed correctly. The decoder also hands its fields to `describe_binary16`, which prints
them as the authoritative breakdown.

**Proof.** Exhaustive. Domain 65,536, all checked. `bad == 0`.

**Locking test.** `INV-1: binary16 decode/encode is the identity on all 65536 patterns`.

---

## INV-2 — the same for bfloat16

**Statement.** For every `p` in `0..0xFFFF`, `BFloat16::decode(p).encode() == p`.

**Why needed.** As INV-1. bfloat16 has a second narrowing path (`of_f32_round`,
`of_f32_truncate`) that could in principle produce a field combination the decoder
cannot represent; the identity over all patterns is what rules that out.

**Proof.** Exhaustive, 65,536. `bad == 0`.

**Locking test.** `INV-2: bfloat16 decode/encode is the identity on all 65536 patterns`.

---

## INV-3 — `inexact` is true iff the value did not survive

**Statement.** For a representable value, `of_f64(v, mode).inexact == false` **and**
`.bits == p`, for every mode.

**Why needed.** `bits` prints `rounded (inexact)` from this flag, and `FloatConversion`
says an inexact result is "marked, never returned silently". Neither pins the converse:
that `false` means the value survived. A conversion that rounded while reporting
`inexact = false` would print a silently wrong number — the one failure this project is
arranged against.

**Proof.** Exhaustive over 65,536 patterns × 5 modes = 327,680 conversions, excluding
NaN patterns (a signaling NaN is quieted *by definition*, a documented change of the
pattern rather than a rounding of the value). Every one must be exact and unchanged.

**Locking test.** `INV-3: binary16 inexact is exactly 'the value did not survive'`.

---

## INV-4 — the midpoint band is always flagged inexact

**Statement.** For every adjacent pair `(p, p+1)` of finite non-negative binary16
values, the exact midpoint is inexact in all five modes.

**Why needed.** INV-3 proves `false ⇒ exact`. This proves the other direction over the
only values where a rounding can occur: a midpoint is strictly between two
representable numbers, so it cannot be exact. Together they make `inexact` a faithful
report rather than a hint.

**Proof.** Exhaustive over 31,743 gaps × 5 modes. `bad == 0`.

**Locking test.** `INV-4: binary16 midpoint band is always flagged inexact`.

---

## INV-5 — classification is stable under sign

**Statement.** For every 15-bit magnitude `m`, `decode(m).kind == decode(m | 0x8000).kind`,
for both binary16 and bfloat16.

**Why needed.** `describe_*` prints `kind=` from the raw fields and `value=` from a
sign-applied magnitude, and `check` judges them independently. Nothing states that
flipping the sign bit cannot move a datum between `Zero`, `Subnormal`, `Normal`,
`Infinity` and `Nan`. Every consumer behaves as though it cannot — and a test that
covers a class on the positive side only is worthless if it can.

**Proof.** Exhaustive over 32,768 magnitudes × 2 formats. `bad == 0`.

**Locking test.** `INV-5: binary16 and bfloat16 classification is stable under sign`.

---

## INV-6 — `dpd_encode3` is injective on the digit cube

**Statement.** Over all 1,000 triples of digits `0..9`, `dpd_encode3` produces 1,000
distinct 10-bit codes.

**Why needed.** `dpd.mbt` claims the 24 redundant codes are "unreachable, because the
equations are injective on digits 0..9". A collision would make two triples share a
pattern and silently corrupt one of them, and no existing test would see it: the wire
tests round-trip *canonical* patterns, which a collision preserves.

**Proof.** Exhaustive over the cube 10 × 10 × 10. `bad == 0`, `distinct == 1000`.

**Locking test.** `INV-6: dpd_encode3 is injective and its image is exactly 1000 codes`.

---

## INV-7 — DPD decode inverts encode, and the redundant set is exactly the published 24

**Statement.** (a) For all 1,000 triples, `dpd_decode3(dpd_encode3(d1,d2,d3))` returns
the triple. (b) The set of 10-bit codes the encoder cannot produce equals
`dpd_redundant_codes`, exactly 24 codes.

**Why needed.** `dpd_decode3` is total on 1,024 codes *by design*, and
`dpd_decode3_checked` reports redundancy so the wire layer can accept those codes
"without calling them errors". Both rest on the published list being right. A code
listed redundant that is actually canonical would make the decoder report a spurious
redundancy on a legal pattern.

**Proof.** Exhaustive over the cube and over all 1,024 codes. `bad == 0`,
`count == 24`, `mismatch == 0`, `dpd_redundant_codes.length() == 24`.

**Locking test.** `INV-7: DPD decode inverts encode on 1000 codes and the redundant set is exact`.

---

## INV-8 — the decimal wire encoding is injective over the value space

**Statement.** No two distinct `(format, value)` pairs share a `(format, pattern)`.

**Why needed.** `check` prints `round-trip ok` when `encode(decode(w)) == w`. That
verdict only means "the value came back" if two values cannot produce the same
pattern — otherwise it means "the bytes came back", which is weaker than what the
report claims.

**Proof.** Not exhaustive (the value space is astronomically large), so the family is
chosen to hit the one place a collision could hide: the combination field's switch
between its `00/01/10` and `11` forms. For each of the three formats, every digit
count `1..p`, the coefficient at both ends of that count's range, exponents at
`Etiny`, `Etiny+1`, `Emax_top−1`, `Emax_top`, both signs. Size: 3 formats ×
(7+16+34) digit counts × 2 coefficients × 4 exponents × 2 signs = **912** patterns,
all pairwise compared (≈415k comparisons). `collisions == 0`, `bad == 0`.

**Locking test.** `INV-8: decimal encode is injective across the field-boundary family`.

---

## INV-9 — every finite pattern round-trips through its printed decimal

**Statement.** For a legal `Decimal` triple, `parse_decimal(render(v))` returns the
same sign, coefficient and exponent.

**Why needed.** `value` prints `to_scientific_string_of_width`, and the CLI's `check`
verdict plus the entire `dectest` story assume that text is faithful. Nothing states
that reading it back gives the same datum. The re-read goes through `parse_decimal`, so
the renderer and the parser are checked *against each other* rather than each against
itself — a shared bug would still show up because the two walk different code.

**Proof.** Family: decimal32, every digit count `1..7`, coefficient at both ends, five
exponents spanning `Etiny` to `Emax_top` (including 0), both signs = **140** triples.
`bad == 0`, `checked > 0`.

**Locking test.** `INV-9: decimal32 value text re-parses to the same triple`.

---

## INV-10 — the printed binary16 decimal is shortest

**Statement.** For every normal and subnormal binary16 value, the printed text
re-reads to the same pattern.

**Why needed.** `README` / `API.md` describe the printed value as the shortest text
that round-trips. The renderer delegates to `Double::to_string`, whose Ryu output is
shortest — but "the library we call is shortest" is an assumption about a *dependency*,
not a property of this package. If it changed, the printed decimals would silently get
longer and the docs would be wrong.

**Proof.** Exhaustive over all 65,536 patterns, restricted to the **63,486** that are
`Normal` or `Subnormal` (the 2,048 `exp == 31` patterns are Infinity/NaN and the 2
zeros have no significand to shorten). Each is rendered, re-parsed with
`@strconv.parse_double`, converted back, and compared bit for bit. `bad == 0`.

**Note on the count.** The first draft asserted `63488` — the figure `README` quotes
for "non-NaN patterns". That figure counts the two zeros (they are not NaN); this
invariant excludes them because there is no significand to shorten, so the correct
number here is 63,486 and the test says so.

**Locking test.** `INV-10: binary16 printed decimals are shortest (no shorter text round-trips)`.

---

## INV-11 — `digit_count_big` equals the decimal spelling length

**Statement.** For every coefficient any format can hold, `digit_count_big(c)` equals
`c.to_string(radix=10).length()` and equals the digit count of `c`'s range.

**Why needed.** `adjusted_exponent`, `max_exponent_for` and the encoder's digit-count
gate read `digit_count`, while `encode_word` *separately* builds
`coefficient.to_string(radix=10)`. Those two spellings of "how many digits" are now
used side by side in the same function — one from the string it built, one from the
count helper. If they could disagree, the encoder would gate on one number and encode
another, and the gate is what stops `exp_top` from reaching 3 (the `11` combination
form that collides with Infinity/NaN).

**Proof.** Every digit count `1..34` at both ends of its range = 68 coefficients, plus
zero. `bad == 0`, `digit_count_big(0) == 1`.

**Locking test.** `INV-11: digit_count equals the decimal spelling length across the coefficient range`.

---

## Counterexamples found while writing these

Two invariants were **refuted on the first draft**, and the refutations are the
interesting part:

1. **"A run of all 2,048 surrogate code units escapes as 2,048 escapes."** False. A
   run of `0xD800..0xDFFF` passes through `0xDBFF` then `0xDC00`, and that adjacent
   pair *is* a legal surrogate pair which decodes to U+10FC00. So the run is 2,046 lone
   units and one character, and the escape count is 2,046. The test now splits the
   family: leading surrogates only (`0xD800..0xDBFF`) for the "every unit escapes"
   claim, and a separate test asserting that a *valid* pair is decoded rather than
   escaped. The second test is what proves the walk's `i += 2` step, which a
   "no lone surrogate survives" test cannot see.

2. **"`toward_zero` mirrors with the sign."** False, and it cost 2 probes per gap in
   the BN-43-1 sweep. `lo` is always the smaller *magnitude*, so toward-zero is always
   `lo` regardless of sign; only the two directed modes swap. The sweep caught it on
   exactly the two negative probes of every one of the 32,639 gaps.

Both are recorded here rather than quietly fixed, because "the family I chose was the
wrong family" is the failure mode this whole exercise is meant to expose.
