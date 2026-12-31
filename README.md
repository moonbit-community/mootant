# Mootant

**mootant is a community-maintained fork of [turtles.mbt](https://github.com/gpui-mbt/turtles.mbt).** The MoonBit community maintains it independently at [moonbit-community/mootant](https://github.com/moonbit-community/mootant). The two projects have separate packages, executables, release histories and issue trackers. Please report mootant issues in the community repository.

mootant tests how well your MoonBit tests detect changes in behavior. It makes small edits to a temporary copy of your module, runs your tests and reports which edits survived. Your tests and production sources stay in place.

The fork substantially reworks the architecture. The scanner shares a single parser and source-position model with the execution engine. Workers reuse isolated build directories, and the engine can batch compatible mutations into one build. A run journal separates live progress from completed reports. Agents can use exact mutant IDs and QuickCheck witnesses to add a test and verify its effect.

See the [agent CLI guide](docs/agent-cli.md) and [changelog](CHANGELOG.md).

## Install

Use the latest stable MoonBit toolchain. On Windows, building the native executable also requires an MSVC environment. The CLI invokes `moon` at runtime and runs without Python.

### From a checkout

```sh
moon install ./cmd/mootant
```

### From the community repository

```sh
moon install https://github.com/moonbit-community/mootant.git cmd/mootant --branch main
```

### From Mooncakes

The module is `moonbit-community/mootant`. Once version 0.6.0 is published, install its CLI with the following command.

```sh
moon install moonbit-community/mootant/cmd/mootant@0.6.0
```

`moon install` places `mootant` in `~/.moon/bin` by default. Use `--bin <DIR>` for another destination.

### Moving from turtles.mbt

Use `mootant.toml` for project settings and `#mootant.skip` or `// mootant: skip` for exclusions. The CLI writes reports to `.mootant/` and identifies the producer with `mootant_version`. Start with a fresh run and update any scripts that consume reports. mootant ignores upstream output in `.turtles/` and accepts only mootant reports for rechecks.

## First run

```sh
mootant --version          # mootant 0.6.0
mootant --help

cd path/to/your-moonbit-module
mootant --list             # preview mutations
mootant --agent            # run tests and show findings
```

## Agent workflow (current checkout)

Try the boundary fixture from the repository root. For your own project,
replace the fixture path with your module directory and select the relevant
operators. Installed builds with these flags can use `mootant` in place of `moon run cmd/mootant --`.

```sh
moon run cmd/mootant -- --dir fixtures/boundary --operators boundary --list --format json
moon run cmd/mootant -- --dir fixtures/boundary --operators boundary --agent
# The fixture has two survivors. Exit 1 is expected.
moon run cmd/mootant -- --dir fixtures/boundary --agent --rerun-survivors
```

Use `--only <ID>` for one mutant. All previews print IDs. `--agent` shows
focused findings and recheck commands. Add `--format json` for a single
document or `--format jsonl` for events. Progress goes to stderr. A run can
complete with exit 1. On exit 2 check the error and `last-run.json` before
reading any previous report. An empty agent run exits 1. The
[agent CLI guide](docs/agent-cli.md) covers rechecks, verification states,
bounded failure logs, `--retain-logs` and output schemas.

### Synthesize test patches

```sh
mootant --dir . --agent --synthesize-tests --operators boundary --json before.json
```

For survivors, mootant looks for an input that distinguishes the original
function from the edited one. It replays proposed assertions in a temporary
copy and writes Git patches to `.mootant/patches/`. Each patch adds one
white-box test. One assertion can catch several mutants. Add `--pbt-witness`
to include QuickCheck counterexamples in the search.

Synthesis can also compare record fields, distinguish enum tags, and
observe callback order and invocation counts. See the
[operator examples](docs/agent-cli.md#operator-examples).

**Review the expected value against the specification.** The assertion
records the original function's observed output and can preserve a bug.
Synthesis leaves the source, tests, mutation results and gate unchanged.
See [review and recheck](docs/agent-cli.md#review-and-recheck-a-test-patch).

## Typical local usage

```sh
mootant --dir .                    # run all discovered mutants
mootant --dir . --list             # preview mutations without running tests
mootant --dir . --file src/parser  # only mutate paths containing TEXT
mootant --dir . --target native     # run only what moon compiles for native
mootant --dir . --target js --list  # preview the js-active mutation set
mootant --dir . --timeout 120      # per-command timeout in seconds (default 60)
mootant --dir . --json report.json # machine-readable report (schema 4)
mootant --dir . --iterate          # reuse KILLED/UNVIABLE outcomes from the last run
mootant --dir . --affected         # run only tests that can observe each mutant
mootant --dir . --emit-regressions # write regression-test templates for property kills
mootant --dir . --emit-properties  # write property-test skeletons for survivors
mootant --dir . --pbt-witness      # differential QuickCheck witness for survivors
mootant --dir . --pbt-amplify 4    # re-run survivor properties with 4x budget
mootant --dir . --timeout-multiplier 3   # per-phase timeout = 3x the measured baseline (min 10s)
mootant --dir . --operators boundary      # opt in to equality-only comparison mutants
mootant --dir . --operators projection,algebraic,adt --list  # preview semantic edits
mootant --dir . --operators unshare,callback,overshoot --list  # preview callback and short-circuit edits
mootant --dir . --operators schedule,force,representative --list  # preview order, demand and key selection
mootant --dir . --operators bitwise,shift,modulo,negation --agent --synthesize-tests
```

### Parallel execution

```sh
mootant --dir . --jobs 4
```

`--jobs N` runs up to `N` mutants concurrently (validated as a positive integer; default `1`). Each worker gets a persistent `worker-N` workspace with a warm `_build`, restored to its snapshot after every mutant, and the baseline runs one `moon check` and two `moon test` passes before classifying any mutant. Results and the JSON report are always ordered by discovery order, not completion order — parallelism never makes reports flaky.

`--target` passes the selected MoonBit backend to the baseline, mutant checks and tests, the `--affected` test plan, and mutant selection itself. Moon's own `moon test --dry-run` plan decides which source files compile for the backend — mutants in files it does not select are reported **target-inactive**: visible in the console and report, never classified (so they can never inflate the survivor set), and excluded from the score. `--target all` unions Moon's standard backends, `--target js --list` previews exactly what a js run would classify, and any non-empty target value is forwarded for moon to validate — mootant keeps no backend list. The report records the target, and `--iterate` never reuses verdicts from another target.

Note that `moon` itself already parallelizes a single build; `--jobs` parallelizes *across mutants*, so values above ~2× your CPU count only add contention.

## CI usage

After the community release is available, pin the CLI version in CI.

```sh
moon install moonbit-community/mootant/cmd/mootant@0.6.0
mootant --dir . --fail-under 80 --json mootant-report.json
```

By default mootant exits `1` when any mutant survives or times out — the right behavior once a codebase is clean, but awkward when introducing mutation testing to an existing suite. Use `--fail-under` to ratchet the bar gradually:

```sh
mootant --dir . --fail-under 80
```

- `score >= threshold` → exit `0`, even if survivors exist.
- `score < threshold` → exit `1`.
- Setup or baseline failures → exit `2` regardless of thresholds.
- Without `--fail-under`, the previous rule applies: exit `1` on any `SURVIVED` or `TIMEOUT` mutant.

The range `0..100` is validated; fractional values like `--fail-under 79.5` are accepted.

### Mutation score semantics

```
score = killed / viable * 100     where viable = killed + survived + timeout
```

- `UNVIABLE` mutants (which fail `moon check`) are excluded from the score entirely.
- Target-inactive mutants (files the selected `--target` does not compile) are excluded too — they are never classified.
- `TIMEOUT` mutants count as *not killed* — a mutant that makes your tests hang drags the score down instead of being silently forgiven.
- An empty mutation set scores `100` for compatibility. Check `verification` and `selection.selected` first. Agent runs with no viable mutants exit 1.

## Reading results

Per mutant, mootant reports `path:line:column`, `original -> replacement`, and its operator group:

- comparisons: `== ↔ !=`, `> → <`, `< → >`, `>= → <`, `<= → >`
- boolean logic: `&& ↔ ||`
- arithmetic: `+ ↔ -`, `* ↔ /`, unary `-x → +x`
- boolean literals: `true ↔ false`
- conditions: whole `if` conditions → `true` or `false`
- bitwise operators (opt-in `bitwise` group) — replace each of `&`, `|` and `^` with the other two. Synthesis tries overlapping masks and mask constants from the source.
- shifts (opt-in `shift` group) — exchange `<<` and `>>`. A zero shift alone misses a change in direction.
- quotient and remainder (opt-in `modulo` group) — exchange `/` and `%`. With `arithmetic,modulo`, division also has a separate multiplication mutant.
- logical negation (opt-in `negation` group) — remove a prefix `!`. Inequality and short-circuit operators keep their own groups.
- shared results (opt-in `unshare` group) — recompute a callback result at a later use. A cache may store the first value and return a second one.
- callback count (opt-in `callback` group) — invoke a callback twice at one call site, discard the first result and keep the second. Record visited items to check for duplicate work.
- short-circuit lookahead (opt-in `overshoot` group) — visit one more item after a predicate decides a loop result. Check the callback trace or the remaining iterator.
- callback order (opt-in `schedule` group) — evaluate independent calls in the opposite order while preserving the association between inputs and results. Check the visit trace, including indices.
- lazy evaluation (opt-in `force` group) — force a captured cell before a thunk runs or on a branch that would have left the cell untouched. Check how much input was consumed at each step.
- equal representatives (opt-in `representative` group) — exchange equal keys or elements while retaining the associated value. Compare an observable field that equality ignores.
- ADT branches (opt-in `adt` group) — change a branch result while keeping its pattern and guard. Exchange compatible enum tags, confuse an absent option with an explicit value, or exchange `Ok` and `Err`. A compatible payload stays intact. For example, a missing Boolean can become `Some(false)`.
- algebraic alternatives (opt-in `algebraic` group) — replace `A → A` with identity, or `(A, A) → A` with either projection. Integers also get min/max, and Booleans get AND/OR. For example, min and max satisfy commutativity and associativity just like addition. An independent example such as `combine(2, 3) == 5` distinguishes them. Templates follow the signature and do not prove the intended laws.
- projections (opt-in `projection` group) — replace a field or tuple index with a sibling of the same declared type, or replace a parameter passed as an argument with a same-typed peer in that call. Only stable reads rooted at typed parameters qualify. Direct record returns can also use the destination field types when the receiver is imported. Ambiguous declarations and shadowed parameters are skipped.
- boundaries (opt-in `boundary` group): `< → <=`, `> → >=`, `<= → <`, `>= → >` — mutants that only differ at the equality point, so a test suite that checks just below and just above a threshold misses them
- bodies (opt-in `body` group): a whole function body → a trivial literal of the declared return type (`0`/`1`/`-1` for signed ints, `0`/`1` for unsigned, `true`/`false` for `Bool`, `0.0`/`1.0` for floats, `""`/`"xyzzy"` for `String`, `()` for `Unit` or omitted annotations, `None` for `T?`/`Option[T]`, `[]` for `Array`/`FixedArray`, `{}` for `Map`)

Enabling `comparison` and `boundary` together generates both edits at each comparison: the inversion first, then the boundary change. Each carries its own group in the report, so the two are never conflated.

Outcome classification:

- **KILLED** — `moon check` succeeded and `moon test` failed.
- **SURVIVED** — both commands succeeded; tests did not detect the change.
- **TIMEOUT** — checking or testing exceeded the configured timeout.
- **UNVIABLE** — `moon check` rejected the mutated source.

On macOS, `timeout` is not included with the system tools. If GNU coreutils'
`gtimeout` is on `PATH`, mootant uses it to terminate the command's process
group. Without it, a native supervisor starts `moon` in its own process group
and terminates the group on timeout or cancellation. Descendants that detach
into another session or process group are outside that supervisor's scope.

After the summary counts, every `SURVIVED`/`TIMEOUT` mutant is reprinted under `Mutants needing attention:` so the actionable list is at the end of the output.

Every run writes a schema-`4` report and per-survivor unified diffs to `<dir>/.mootant/` (which git-ignores itself): `report.json` plus `survivors/<id>.diff` for each surviving or timed-out mutant. The report adds stable mutant `id`s (FNV-1a over path + byte offsets + original + replacement + group), per-phase baseline durations (`baseline_check_ms`/`baseline_test_ms`), `test_scope`, a `files` fingerprint map, `skipped_files`, `reused` counts, the selected `target` (`null` when `--target` is omitted), and `inactive_mutants`/`inactive_files` for mutants Moon does not compile under that target:

```json
{
  "schema": 4,
  "execution": "completed",
  "run_id": "mootant-run.example",
  "diagnostics": null,
  "selection": { "version": 1, "scope": "configured", "discovered": 7,
    "diff_excluded": 0, "target_inactive": 1, "shard_excluded": 0,
    "selected": 6, "classified": 6, "diff": null, "shard": null },
  "module": "/abs/path",
  "mootant_version": "0.6.0",
  "moon_version": "moon 0.1.20260920 (914d7da 2026-09-20) ~/.moon/bin/moon",
  "target": "native",
  "inactive_mutants": 1,
  "inactive_files": ["js_only.mbt"],
  "baseline_duration_ms": "216",
  "baseline_check_ms": "70",
  "baseline_test_ms": "146",
  "test_scope": "module",
  "mutants": [
    { "id": "m-e7ccdf47c3b8bc0b", "path": "math.mbt", "line": 3, "column": 5,
      "offset": 47, "end": 48, "group": "arithmetic",
      "original": "+", "replacement": "-", "outcome": "KILLED",
      "duration_ms": "202", "reused": false }
  ],
  "summary": { "killed": 6, "survived": 0, "timeout": 0, "unviable": 0,
               "reused": 0, "score": 100 }
}
```

### Restrict mutations to a diff

Run `git -c diff.suppressBlankEmpty=false diff --find-renames --relative --no-ext-diff --no-textconv --no-color --src-prefix=a/ --dst-prefix=b/ BASE...HEAD -- . > change.diff`, then pass `--in-diff change.diff`. The diff path is relative to the current directory; paths inside it are relative to `--dir` and must match filesystem entry spelling, including case. Mootant validates the represented new-side context and additions against the current source, then selects mutants whose byte spans intersect added lines. It does not run Git or apply the patch. Invalid input, paths identified as unsafe, or mismatched represented lines cause exit 2 before the baseline; an empty diff is valid. Input is limited to 64 MiB and 200,000 physical lines (including an unterminated final line); larger patches fail closed before per-line parsing allocations. Split larger changes into smaller patches or omit `--in-diff` for a full run. The command explicitly disables Git’s blank-context prefix suppression, which this parser does not support. Standalone unified sections retain all paths literally, including `a/` or `b/` directories. Prefix removal requires a full `diff --git` header; extracting prefixed hunks without that header makes their paths literal. The recommended Git command above is unchanged.

Path inspection and source reads are separate filesystem operations. If another process can modify the module concurrently, it can temporarily replace a checked file or parent directory with a symlink and cause a read outside the module. Snapshot rechecks can detect persistent mismatches, but cannot prevent the redirected read or reliably detect a transient replacement. Run diff selection only on a checkout that untrusted processes cannot modify during the run; mootant does not lock the working tree.

Diff selection is partial: deletions, unchanged lines, test-only and manifest-only changes cannot establish a full-module result. An empty selection still runs the baseline and its 100% score describes the empty set. Omit `--in-diff` for a full configured run. The report records the scope, exclusions, selected and classified counts, and an FNV-1a fingerprint of the raw diff. The fingerprint detects ordinary changes but is not a security hash. Validation covers only the represented new side, not the entire original revision or changes outside the diff.

Schema 4 adds `execution`, `run_id`, `diagnostics`, and `selection`. Existing schema 3 reports cannot be reused by `--iterate`; the first run after upgrading classifies mutants again. Reuse from completed schema 4 subset runs still requires unchanged inputs and matching tool versions and mutant identities.

### Survivor analysis (opt-in)

Three opt-in analyses split the `SURVIVED` bucket — all off by default, so a plain run changes nothing:

- `--emit-properties` writes `<output>/properties/<mutant-id>.mbt` skeleton tests for survivors whose parameter and return types have `Arbitrary + Shrink + Debug` instances. The shape is chosen from the signature: idempotence + involution for `(A) -> A`, commutativity + associativity for `(A, A) -> A`, a round-trip for `encode`/`decode`-style pairs, otherwise a `@quickcheck.check` stub over the parameter tuple. Each generated file starts with the marker `// mootant: generated property suggestion` plus the producing target; each run sweeps unchanged suggestions that are no longer in the live set (a target switch removes a native-only mutant's suggestion) while never touching unmarked files. User tests are never edited — drop a skeleton into the package's tests when it looks right.
- `--pbt-witness` runs a differential witness on eligible survivors: for each surviving `fn f`, a temporary workspace gets a renamed copy of the original body plus a white-box `@quickcheck.check(args => f(args) == f__mootant_orig(args))` and a determinism guard. If QuickCheck falsifies the equivalence, the counterexample is recorded as `"witness"` — strong evidence the mutant is a real gap. Ineligible survivors report `witness_skipped`: `"effects-unknown"` (mutable state, async, non-core calls, trait dispatch — anything the call-graph analysis cannot prove pure), `"recursive"` (the fn sits in a recursive SCC — an unbounded self-rewriting copy could diverge), `"cfg"` (a `#cfg(...)` declaration), `"nondeterministic"` (the guard falsified — `f(args) != f(args)`), `"name-collision"` (no collision-safe helper name left after 16 tries) or `"harness-error"`. `witness`/`witness_skipped` fields appear only on survivors the analysis ran for; `witness: "none"` means the harness ran and did not falsify.
- `--pbt-amplify <N>` re-runs each survivor's module tests with the property budget scaled ×`N` (`count = 100*N`, or `existing*N` for explicit counts) and seeds shifted, in a temporary workspace. A mutant killed only after amplification reports `KILLED` with `"amplified": true`.

Purity inference remains conservative when visible imports have conditions: if an external call's package identity cannot be established, it is skipped as `effects-unknown`, not treated as pure or given a witness. QuickCheck binding is a separate, narrower lookup: unrelated conditions and conditions proven false for an explicitly selected target (or constant false conditions) do not suppress an otherwise unambiguous binding. An unspecified target is not guessed. If source tests are recompiled under white-box imports with incompatible aliases, the source-appended harness can remain unsupported and reports `harness-error`, never `witness: "none"`.

All three respect `--target`: every Moon invocation is forwarded through the same target-aware helper, target-inactive mutants get no analysis, and `--iterate` never reuses witness/suggestion/amplification results across a target change. The witness harness is appended to the mutated copy of the function's own file, so it inherits that file's `targets` applicability — `--target all` compiles it on every backend where the function exists.

`--output-dir <path>` relocates the report directory; `--json` additionally writes a plain report anywhere for CI. `--iterate` loads the previous `<output-dir>/report.json` and reuses `KILLED`/`UNVIABLE` outcomes for mutants whose file content hash and identity tuple are unchanged (marked `"reused": true`); `SURVIVED`/`TIMEOUT` mutants always re-run. Reuse is refused wholesale for affected-scope runs, incomplete reports, unknown Moon versions, or when the schema, mootant version, Moon version, target, or mutation engine settings differ, or when *any* fingerprinted file changed since the report — sources, tests, `moon.pkg`, `moon.mod`, `mootant.toml` — since a verdict may owe its outcome to a file the mutant never touches. `--affected` is opt-in test selection: it parses `moon test --dry-run` to learn the package graph and runs `moon test -p` on just the mutated package plus packages whose test targets transitively link it, falling back to a module-wide run whenever resolution is uncertain. Under an explicit `--target` that same target-aware dry-run is what marks inactive mutants, so selection and test planning can never disagree. An empty mutation set still produces a schema-4 report with `mutants: []`; `--list` never runs tests.

## Kill attribution and determinism

With schemata enabled, mootant embeds eligible edits in one build and selects an ID for each test run. Moon checks each new runtime import before the package joins the batch. A package with a rejected import, such as one that creates a dependency cycle, falls back to per-mutant execution while other packages can still share the build. Mootant can invoke the compiled test binaries directly and rechecks direct-runner timeouts through Moon's parallel runner. Use `--no-schemata` to compile and test each mutant separately. Schema-4 reports record the configured engine in `mutation_engine`. Iteration re-evaluates reports that lack this field.

Moon-driven tests use `moon test --test-failure-json`. Direct runs read failure records from the generated test driver. Mootant runs snapshot tests in verification mode, so their expectations stay fixed for each mutant.

For each `KILLED` mutant the report adds a `killed_by` array attributing the kill to concrete tests. Each entry carries `package`, `filename`, `index`, `test_name`, a `kind` (`"Property"`, `"Snapshot"`, `"DocTest"`, or `"Assertion"`), and for property kills the shrunk `counterexample` string. On moon 0.1.20260920 doc tests report an empty `test_name` — `.mbt.md` files under their own filename, docstring `mbt check` blocks under the source `.mbt` file — which is how `DocTest` is detected. If the structured stream is missing or unparseable (older moon, crashed test binary, abort before tests ran), the verdict still comes from the exit status and the row carries `"killed_by": []` with `"attribution": "unavailable"`. The summary gains `kills_by_kind` (per-kind kill counts) and `property_only_kills` — mutants only a QuickCheck property caught, the headline value of PBT.

With `--emit-regressions`, every mutant killed by a property with a shrunk counterexample also gets a `regressions/<mutant-id>.mbt` template in the output directory: a paste-ready black-box `test` block recording the counterexample, the killing test's location, and the mutant's edit, ready to fill in with a call to the function under test. The report's additive `regressions` field lists the emitted paths. The flag only writes into the output directory — the module's own test files are never touched — and stale templates are swept on each opt-in run.

Each of the `survivors`, `regressions`, and `properties` directories records the filenames and content fingerprints it generated in `.mootant-generated.json`. Mootant replaces or removes an artifact only while its bytes match that record. It warns and skips a conflicting filename, including output from older versions without an index. To regenerate older output, choose a fresh output directory. Keep the directory private to one run at a time.

The baseline runs the test suite **twice** on the pristine copy, restoring the workspace snapshot in between so each run sees the state every mutant starts from. If the two runs disagree on which tests fail, the run aborts as a setup error naming the unstable tests — a flaky oracle would make every verdict meaningless. Keep QuickCheck's fixed default seed or pass an explicit `seed~`; never derive seeds from time in tests used as a mutation oracle.

## Configuration

If `mootant.toml` exists in the target MoonBit module root, mootant reads mutation selection from it before scanning sources.

```toml
include = ["src/", "lib/"]
exclude = ["generated/", "vendor/"]
operators = ["comparison", "boolean", "arithmetic", "literal", "condition"]
```

- `include`: optional path substrings; when non-empty, at least one must match the normalized relative source path.
- `exclude`: optional path substrings; matching sources are skipped.
- The default operators are `comparison`, `boolean`, `arithmetic`, `literal`, and `condition`. Selecting `condition` alone replaces whole `if` conditions. Selecting `boolean` alone changes logical operators. Opt-in groups are `body`, `boundary`, `projection`, `algebraic`, `adt`, `unshare`, `callback`, `overshoot`, `schedule`, `force`, `representative`, `bitwise`, `shift`, `modulo`, and `negation`.
- CLI `--operators <LIST>` takes a comma-separated group list and replaces the `mootant.toml` list wholesale, e.g. `mootant --dir . --operators body,comparison` or `mootant --dir . --operators comparison,boundary`.
- `boundary` is spelled exactly `boundary` (no alias). Naming only it runs four mutants and no comparison inversions; naming it together with `comparison` runs both at each comparison.

The `body` group skips functions it has no typed literal for — user-defined types, `Result`, tuples, type parameters — rather than generating UNVIABLE mutants, and it never touches `test` blocks, `async` functions, `extern`/FFI declarations, or bodies that are already a single trivial literal.

### Skipping blocks

A top-level block is excluded from mutation discovery when it carries the `#mootant.skip` attribute, or when a `// mootant: skip` line comment leads it (the comment also works inside the block's body):

```mbt
///|
#mootant.skip
pub fn fragile() -> Int {
  1 + 2
}

// mootant: skip
///|
pub fn also_skipped() -> Int {
  3 + 4
}
```

`--list` reports how many blocks were skipped this way.

- CLI `--file` remains an additional filter on top of `mootant.toml`. Repeated filters match any of the supplied substrings.
- Test files remain excluded by default and cannot be enabled through this configuration.

The configuration parser intentionally supports a small TOML-compatible subset: top-level arrays of double-quoted strings, comments, trailing commas, and multiline arrays. Unknown keys and operator groups are rejected instead of silently ignored.

## Safety model

`mootant` never runs tests in the module's working tree. The module is copied into a temporary directory, excluding `.git`, `target`, `_build`, `.mooncakes`, `.moon`, and `node_modules`. The copy keeps the caller's read/write/execute permissions on files and directories and recreates symlinks that resolve inside the module as links; symlinks that point outside the module are dereference-copied so writes cannot escape the workspace, and dangling links are a hard error.

The first copy is a pristine `reference` tree, snapshotted before any test executes. The baseline runs `moon check` and `moon test` on a disposable `baseline` copy of that reference — a failure there is a setup error (exit `2`), not a mutant outcome — so state written by the baseline cannot leak into mutants either. Each mutant then runs in one of `jobs` persistent `worker-N` workspaces copied once from `reference`: the mutation is written in place, classified, and the workspace is swept back to its manifest snapshot — recorded bytes are restored and any file the snapshot did not contain is deleted — so state written by earlier runs (sentinels, caches, generated files) cannot leak into later classifications, and mutant order cannot change results. `_build` stays warm inside each workspace, which is where most of the speedup comes from. This holds under `--jobs N` as well: workers share the read-only `reference` and never share a workspace. The temporary directory is removed when the run finishes.

Nested MoonBit modules — child directories carrying their own `moon.mod`/`moon.mod.json` — are excluded from discovery: the root module's `moon test` cannot reach their code, so their mutants would falsely survive.

On Windows, symlinks require privilege elevation and are dereference-copied instead of recreated.

## Using the scanner as a library

Import `"moonbit-community/mootant/mutation"` from the current source checkout to scan a
string and apply individual edits in memory. The scanner returns candidates
and skipped blocks in discovery order. See [the library example](docs/moonbit-parser.md#moonbit-boundary)
for the operator predicate and UTF-8 offset contract.

## Implementation notes

`mootant` itself is a native MoonBit executable. The CLI, configuration parser, mutation discovery/application, temporary-workspace handling, subprocess execution, timeout handling, bounded parallelism, classification, and JSON reporting are all written in MoonBit. There is no Rust or Cargo implementation.

The project currently uses:

- `moonbitlang/async` for subprocess execution, cancellation, timing, the worker-pool task group, and async filesystem operations
- `moonbitlang/parser@0.4.10` for syntax-aware mutation candidate discovery
- `moonbitlang/core/path` for platform-specific path operations
- `moonbitlang/x@0.5.10` for SHA-256 verification in the offline annotation tool
- `moon check` and `moon test` for mutant classification

Comments, strings, character literals, test files (`*_test.mbt`, `*_wbtest.mbt`), generated/build directories, and function arrows are excluded by syntax rather than lexical heuristics. Candidate discovery is driven by the pinned experimental parser AST; parser diagnostics abort discovery instead of triggering a lexical fallback. Discovery, schemata and survivor analysis share parsing and UTF-8 position conversion in `internal/source`; see `docs/moonbit-parser.md`.

## Development

### Experimental proof companion

An opt-in source-checkout companion combines source-exact helper mutation,
independent model tests, the reviewed official MoonBit→Why3→Z3 export backend,
and deterministic PBT regression/remutation replay. Its first profile covers
only three GPUI range/Unicode helpers. It keeps runtime kills and actual proof
counterexamples separate and does not change the native default command or
existing reports. See [the bounded profile and its limitations](docs/moonbit-verification-profile.md).

Run the native engine checks and CLI examples from the repository root.

```sh
moon update
moon fmt --check
moon check --target native --deny-warn
moon test --target native
moonx moonbit-community/mooncram@0.1.3 test e2etests --target native --timeout-ms 120000
moon run scripts/self_report.mbtx -- --self
moon -C fixtures/boundary test
moon run cmd/mootant -- --dir fixtures/boundary --operators boundary --timeout 60 \
  --json /tmp/boundary-report.json || test $? -eq 1
moon run scripts/verify-boundary.mbtx -- /tmp/boundary-report.json
```

### Continuous integration

[Check](.github/workflows/ci.yml) runs on pushes to `main`, pull requests and
manual runs. It checks and tests the native backend on Linux, macOS and
Windows. Linux runs the [CLI examples](e2etests/cli.md), validates the
generated interfaces and package, and uses MoonBit scripts for mutation,
recheck, PBT and timeout scenarios. The regular workflows need no Python
interpreter. See the [verification guide](docs/verification.md) for individual
commands and the [offline PR annotation guide](docs/offline-pr-annotations.md)
for validating a completed diff report.

## Publishing a release

1. Update `version` in `moon.mod` and `mootant_version` in
   `cmd/mootant/config.mbt` together. Merge the change into `main`.
2. Open **Actions → Publish → Run workflow** on the default branch.
   **The default run publishes a release.** For a build-only preview, select
   `dry_run` before starting the workflow. A preview needs no registry credentials.
3. The Mooncakes job validates the package name and version, rejects existing
   Git tags and publishes `moonbit-community/mootant` on a live run. The four
   native builds run in parallel with this job. A slow or failed build cannot
   block the registry upload.
4. Once Mooncakes and all four builds succeed, a live run creates the
   `vX.Y.Z` tag and GitHub Release at the workflow commit.

**If a build fails, check the Mooncakes job summary first.** The package may
already be published even if the workflow is red. After a successful upload,
retry only the affected build or GitHub Release job in the same run while the
artifacts are available (seven days). Rerunning the whole workflow would
attempt to publish the same version again.

The community repository needs access to the organization secret
`MOONCAKES_MOONBIT_COMMUNITY_TOKEN` containing the Mooncakes credentials JSON.
Only the GitHub Release job requests `contents: write`. Ordinary pushes and
tag pushes never publish.

Release assets are `mootant-linux-x86_64`, `mootant-linux-aarch64`,
`mootant-darwin-aarch64` and `mootant-windows-x86_64.exe`. Running any of them
requires the MoonBit toolchain.

## Planned follow-ups

JUnit reports and smarter default test selection are still open.
