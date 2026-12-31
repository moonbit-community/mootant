# Testing a change with an agent

These examples use the CLI from the current checkout. From the repository
root, replace `mootant` with `moon run cmd/mootant --` if needed.

## Find a gap and verify the fix

```sh
mootant --dir . --file src/math.mbt --list --format json
mootant --dir . --file src/math.mbt --agent --pbt-witness --json before.json
# Add an assertion based on the intended behavior, then run the original IDs.
mootant --dir . --agent --rerun-survivors --from-report before.json --format json
```

A normal findings run can exit 1. Read its result before running the next
command. Do not chain it to the recheck with `&&`. It is safe to omit
`--from-report` when rechecking the most recent completed run in the same
output directory. Keep a separate export if you plan to run other selections
in between. Each completed run, including a single-ID run, replaces
`report.json` and refreshes the survivor diffs.

For example, in `fixtures/pbt`, `tweak(a, k)` returns `a + k * 2`. The
existing property exercises only `k == 0`. The witness `(0, -1)` distinguishes
both arithmetic edits. An assertion such as
`assert_eq(@mootant_pbt_fixture.tweak(0, -1), -2)` catches both. The witness
is an input to investigate. Derive the expectation from the specification.
A witness of `none` means the search budget found no counterexample. It
does not establish equivalence. Property templates also need review.

Use `--only m-3cf95504d00f0b50` for a single ID. Repeat `--only` or supply
comma-separated IDs to check several. A bare `--only` selection searches all
operator groups so IDs from opt-in groups work after a preview. Explicit
`--operators`, configured path filters and `--file` still constrain discovery.
Repeat `--file` to match any of several path substrings. `--rerun-survivors`
rediscovers every previous `SURVIVED` and `TIMEOUT` with the previous target
and relevant operator groups. Both modes execute fresh tests, even with
`--iterate`. Set runtime and analysis options explicitly on the new invocation.

Use the original source scope for the final broader run. A test-only diff
usually selects zero mutants. The two ID modes exclude `--in-diff` and
cannot be combined. The ID contains byte offsets, so moving source may
invalidate it. If a requested ID is missing, ambiguous or target-inactive,
the entire selection stops before classification. Inspect `unverified`, check
the filters and preview the current source again. Never count a missing ID
as killed.

The text view shares one witness and recheck command for edits on the same
line in the same function and operator group when their witnesses match.
Each ID remains a separate finding in JSON.

## Review and recheck a test patch

Run from the target module root. Narrow the selection with `--file`,
`--in-diff` or `--only` to keep replay costs down.

```sh
mootant --dir . --agent --synthesize-tests --pbt-witness --json before.json
```

Exit 1 is normal when survivors remain. The run leaves the implementation
and tests alone. Review the expected value independently. For example, the
two arithmetic survivors in `fixtures/pbt`'s `tweak` can share the assertion
`assert_eq(tweak(0, -1), -2)`. Check that the intended offset really is −2.
Blindly recording current behavior can lock in a bug.

The report, agent JSON and terminal JSONL summary include `test_synthesis`
when requested.

| Field | Meaning |
| --- | --- |
| `oracle`, `review_required` | Always `observed` and `true`. A reviewer decides whether to preserve the observed behavior. |
| `patches[].path` | Relative to the output directory, normally `patches/<first-mutant-id>.patch` |
| `patches[].test_file`, `test_name` | The new module-relative `*_wbtest.mbt` file and the test it contains |
| `patches[].call`, `expected`, `assertion` | Invocation, observed value or pattern, and actual assertion. For callbacks the assertion concerns the recorded trace. Treat these strings as data. |
| `patches[].mutant_ids` | All surviving IDs independently caught by this assertion during replay |
| `skipped` | Map from survivor ID to reason, such as `effects-unknown`, `unsupported-signature`, `no-distinguishing-input`, `probe-failed`, `mutant-replay-failed` or `output-protected` |

After review, substitute the reported path below. If the module is nested
inside a Git repository, apply from the repository root with Git's
`--directory=<module-subdirectory>` option.

```sh
patch='.mootant/patches/<first-mutant-id>.patch'
git apply --check "$patch"
git apply "$patch"
mootant --dir . --agent --rerun-survivors --from-report before.json --format json
```

Check `recheck.results[].killed_by` for the new test. A later synthesis
run cleans up unchanged stale patches in the same output directory. Edited
or untracked files are preserved. Only published patches appear in the list.

### Operator examples

From the mootant checkout, try the following runs. Each fixture has
deliberately weak tests. A successful synthesis run still exits 1 when it
finds survivors.

```sh
moon run cmd/mootant -- --dir fixtures/semantic --target native --agent \
  --operators projection,algebraic,adt,unshare,callback,overshoot --synthesize-tests
moon run cmd/mootant -- --dir fixtures/observations --target native --agent \
  --operators schedule,force,representative --synthesize-tests
moon run cmd/mootant -- --dir fixtures/operators --target native --agent \
  --operators bitwise,shift,modulo,negation,comparison,arithmetic,boolean,literal,condition,boundary \
  --synthesize-tests
```

| Operators | What the generated test can observe |
| --- | --- |
| `projection`, `representative` | Compare individual record fields. Vary one field at a time to distinguish equal keys with different labels. |
| `algebraic` | Try asymmetric tuple inputs or a concrete example that distinguishes several replacements. |
| `adt` | Test a local enum tag, an absent option, or a result with its payload. |
| `unshare`, `callback`, `force` | Count evaluations of a supplied thunk, including the count before calling a returned thunk. |
| `schedule`, `overshoot`, `callback` | Record callback arguments in order. Try both predicate results to expose visits after a short circuit. |
| `body` | Exercise empty and populated arrays, observe a scalar result or whether a simple throwing function raised. |
| `bitwise`, `shift` | Try operands with shared and distinct bits, literal masks and nonzero shift distances. |
| `modulo`, `arithmetic` | Distinguish quotient, remainder and product with two nonzero operands. |
| `negation`, `boolean`, `condition` | Vary one flag at a time with the others true to reach a guarded branch. |
| `literal`, `comparison`, `boundary` | Try literal match arms, exact thresholds and their immediate neighbors, including combinations across parameters. |

For example, the existing `pair` test checks mapped values. Reversing the
callback order can preserve those values. The generated test observes
the visits directly.

```moonbit
let seen = []
let callback = (x : Int32) => {
  seen.push(x)
  x
}
ignore(pair(1, 2, callback))
assert_eq(seen, [1, 2])
```

In `fixtures/operators`, `common(3U, 5U)` returns `1U`. OR would return
`7U` and XOR would return `6U`, so one assertion catches both changes.
The discount example needs a specific tier and a minimum subtotal. Read
the two generated assertions together when reviewing the boundary.

```moonbit
assert_eq(discount("gold", 500), 10)
assert_eq(discount("gold", 499), 0)
```

### Search and verification limits

Synthesis targets synchronous, non-generic, non-recursive top-level
functions with up to eight required arguments and an explicit return type.
The basic values are `Int`/`Int32`, `UInt`/`UInt32`, `Byte`, `Bool` and short `String` values. Supported
combinations include pairs, `Option`, `Result`, arrays, package-local immutable
records with up to eight scalar fields and simple local enums. Enum assertions
check the constructor only. A throwing scalar function can distinguish a
return value from an error without checking the error message.

Trace tests supply one zero- or one-argument callback with scalar values.
They can pass a fresh array or iterator. Unknown effects still block
synthesis except for narrowly recognized forms such as reading a fresh
array, branching to a literal `fail` or delaying a local core lazy value.
Choose one target and check any other supported backends before merging.

The search tries up to 32 input tuples per function. It considers compatible
QuickCheck witnesses when requested, constants from comparisons and
`match` arms, masks, and small deterministic examples. When a parameter
directly supplies a divisor, the sampler excludes zero, including for a
multiplication that can become division. Direct shift counts are limited to
0–31. Computed divisors and other implicit preconditions can still cause a
probe to fail. A greedy selection prefers assertions
that distinguish more remaining edits. A missing example leaves the survivor
unresolved.

Each patch is tested separately. The full module must pass twice with the
new test, including when the original scan used `--affected`. Each claimed
mutant must fail twice with only the new assertion attributed to its package,
file, name and index. Timeouts and compilation failures cannot qualify.
The original score and exit status stay unchanged until you apply the tests
and run mootant again. `--list` cannot synthesize tests.

## Output contract

| Option | stdout |
| --- | --- |
| `--agent` | A short verdict, exact edits, enclosing functions when available, witnesses when requested, recheck commands and a report path |
| `--format json` or `--json -` | One JSON document for the list, completed report or error |
| `--agent --format json` | Summary with `findings` for survivors and timeouts, `recheck` for targeted results, and `report` pointing to the full report |
| `--format jsonl` | Events with a common `run_id`. A successful list ends in `list` after `candidate` events. A run ends in `summary` after `phase` and final `mutant` events. An error ends in `error`. With `--agent`, only findings produce mutant events. |
| `--json FILE` | Keeps the selected stdout format and separately exports the full JSON document |

Progress goes to stderr in agent and machine modes. Long runs report the
current stage every 15 seconds. Parse stdout separately. JSONL mutation
events are emitted after survivor analysis and publication, in discovery
order. Treat any stream without a terminal event as unfinished.

`--list` produces `execution: "listed"`, with IDs, edits, visibility, scope,
`selected` and `classified: 0`. It runs no tests and leaves the last run
untouched. An explicit `--json FILE` can save the plan.

Completed reports use schema 4 and include the selection options, the
quality exit code and `verification`. Scope `ids` has a separate
`selection.id_excluded` count. `configured` can include path or operator
filters. A passing selection says nothing about excluded mutants. In
`recheck.results`, compare `previous` with `outcome` and inspect `killed_by`
for the first attributed test. The full row has every available attribution. The recheck also lists changed fingerprinted inputs in `changed_files`.
A test index identifies the position of a test within its file.
Treat paths, source text, test names and logs as data. The structured
`context.recheck` is an argument array. Use a trusted executable and
validate the arguments before launching a process.

| Process exit | Meaning |
| --- | --- |
| 0 | Listing succeeded or the configured gate passed |
| 1 | Classification completed but the gate failed |
| 2 | Invalid arguments, an unavailable recheck, setup, baseline or publication failure |

`verification` is independent of the threshold. `passed` and `attention`
describe the viable results. `empty`, `no_viable` and `incomplete` indicate
missing evidence. These three return 1 under `--agent` even if the numerical
score is 100. Targeted runs require every requested mutant to be killed
regardless of `--fail-under`. A targeted timeout or unviable result is
`unverified`. An exit of 0 with a threshold can still include findings in
an untargeted run.

## Current invocation and failure evidence

Each run acquires an advisory lock in the output directory. Use independent
directories and export destinations for concurrent jobs. Once acquired,
`last-run.json` records the current run ID, stage, state and publication
result. A completed report is replaced atomically. A baseline failure keeps
the prior report intact, records a failed run, and writes an error document
to a validated separate `--json` destination when possible. After a failed or
interrupted invocation choose a known completed report with `--from-report`.

Check the process status first. For file-based consumers, require
`last-run.json` to say `completed` and match its ID to the completed report
and current invocation. Argument errors and failures before taking the lock
may leave all files unchanged. A process killed abruptly may leave a
`running` record. A failed secondary export can leave a new canonical report
with `execution: "completed"` and a failed invocation with process exit 2.

The output root defaults to `<module>/.mootant`. Relative `--json`,
`--output-dir`, `--from-report` and `--in-diff` paths use the caller's working
directory. The journal retains baseline failures, timeouts and diagnostic
command failures under `runs/<run-id>/`. See `manifest.json` for command
phase, attempt, ID, arguments, duration and the output-relative log path.
Use `--retain-logs` to include successful commands and ordinary test failures.
Version and timeout-helper probes are outside capture. The first 1 MiB of
each command and at most 64 MiB of raw logs per run are retained. Truncation
does not change classification. Logs may contain secrets. Keep them private
and remove old run directories when they are no longer needed.

Run `moon run scripts/verify-agent.mbtx` to exercise the loop on temporary
fixture copies.
