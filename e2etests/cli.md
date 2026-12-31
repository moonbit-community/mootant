# mootant CLI

Run from the project root with
`moonx moonbit-community/mooncram@0.1.3 test e2etests --target native`.
These examples exercise the local native package. Reports go under the
ignored build directory, separate from the user's last mutation run.

## Installation and help

```mooncram moonbit-community/mootant
$ moonx moonbit-community/mootant/cmd/mootant --version
@STDOUT
mootant [0-9]+\.[0-9]+\.[0-9]+ (regex)
@STDERR (empty)

$ moonx moonbit-community/mootant/cmd/mootant --help
@STDOUT
mootant - mutation testing for MoonBit
Community fork of turtles.mbt, maintained separately at moonbit-community/mootant.

Usage: mootant [OPTIONS]

Options:
  -d, --dir <PATH>        MoonBit module directory (default: .)
      --target <TARGET>   Moon backend for check/test/planning (e.g. native, all)
      --timeout <SECS>    Per-command timeout (default: 60)
  -j, --jobs <N>          Run up to N mutants in parallel (default: 1)
      --fail-under <PCT>  Exit 1 if the mutation score is below PCT (0-100)
      --file <TEXT>       Match path substrings (repeat for alternatives)
      --in-diff <FILE>    Select mutants intersecting validated added lines
      --only <ID>         Recheck exact IDs (repeat or comma-separate)
      --rerun-survivors   Recheck prior SURVIVED and TIMEOUT IDs
      --from-report <FILE>  Choose the completed report for --rerun-survivors
      --agent             Compact findings, witnesses and recheck commands
      --format <FORMAT>   stdout: text (default), json, or jsonl
      --json <PATH>       Export report or list as JSON (- for stdout)
      --retain-logs       Keep bounded command logs, which may contain secrets
      --output-dir <DIR>  Report + survivor diffs (default: <dir>/.mootant)
      --iterate           Reuse KILLED/UNVIABLE from the previous report
      --timeout-multiplier <N>  Timeout = N x baseline (floor 10s)
      --affected          Experimental: scope tests to affected packages
      --operators <LIST>  Comma-separated operator groups (overrides
                        mootant.toml; opt-in: body, boundary, projection,
                        algebraic, adt, unshare, callback, overshoot,
                        schedule, force, representative, bitwise, shift,
                        modulo, negation)
      --emit-regressions  Write regression-test templates for property kills
      --emit-properties   Write property-test suggestions for survivors
      --synthesize-tests  Verify test-only patches for survivors (review observed values)
      --pbt-witness       Differential QuickCheck witness for survivors
      --pbt-amplify <N>   Re-run survivor properties with N x count and fresh seeds
      --no-schemata       Disable mutant schemata (compile each mutant separately)
      --list              List mutations without running tests
      --version           Print the mootant version and exit
  -h, --help              Print help

Default groups: comparison, boolean, arithmetic, literal, condition
  mootant --list --format json
  mootant --agent --file src/math.mbt --pbt-witness
  mootant --agent --synthesize-tests --operators boundary
  mootant --agent --rerun-survivors
Exit 0: listed or gate passed. Exit 1: survivor, timeout or gate missed.
Agent runs also exit 1 for no viable mutants or skipped files.
Exit 2: invalid arguments, unverified ID, setup, baseline or output error.
Read last-run.json before using report.json. Empty scores prove nothing.
@STDERR (empty)
```

## Plan the scope

A list includes exact IDs without running tests. The boundary operator is
opt-in. A target restriction shows excluded files separately.

```mooncram moonbit-community/mootant
#cwd(..)
$ moonx moonbit-community/mootant/cmd/mootant --dir fixtures/boundary --operators boundary --list
@STDOUT
Found 4 mutation(s).
comparisons.mbt:8:5: < -> <= [public] [boundary] [m-ff3933687451775e]
comparisons.mbt:13:5: <= -> < [public] [boundary] [m-684f56120b68f8c7]
comparisons.mbt:18:5: > -> >= [public] [boundary] [m-7ab9ecb5780c7854]
comparisons.mbt:23:5: >= -> > [public] [boundary] [m-96f292d79ccd918b]
@STDERR (empty)

$ moonx moonbit-community/mootant/cmd/mootant --dir fixtures/targets --target js --list
Found 5 mutation(s).
common.mbt:3:5: + -> - [public] [arithmetic] [m-b61238a564afd8ec]
common.mbt:9:5: + -> - [public] [arithmetic] [m-cb7cd122e5ed0f36]
js_only.mbt:3:5: - -> + [public] [arithmetic] [m-4f490b2b377bf97b]
Target js: 2 target-inactive mutation(s) not listed
  target-inactive: native_only.mbt
```

## Interpret a completed run

Only the run ID and the executable path vary. Progress belongs on stderr.

```mooncram moonbit-community/mootant
#cwd(..)
$ moonx moonbit-community/mootant/cmd/mootant --dir fixtures/basic --agent --target native --output-dir _build/mooncram/basic
passed | configured | selected 6/6 | killed 6 | survived 0 | timeout 0 | unviable 0
Target: native
Gate exit 0 | run mootant-run.* (glob)
Report: _build/mooncram/basic/report.json

$ moonx moonbit-community/mootant/cmd/mootant --dir fixtures/boundary --operators boundary --agent --output-dir _build/mooncram/boundary
attention | configured | selected 4/4 | killed 2 | survived 2 | timeout 0 | unviable 0
Gate exit 1 | run mootant-run.* (glob)
"" (escaped)
SURVIVED m-ff3933687451775e comparisons.mbt:8:5 below [boundary]
  - x < 10
  + x <= 10
  Recheck: * --agent --dir fixtures/boundary --only m-ff3933687451775e --operators boundary --output-dir _build/mooncram/boundary (glob)
"" (escaped)
SURVIVED m-7ab9ecb5780c7854 comparisons.mbt:18:5 above [boundary]
  - x > 10
  + x >= 10
  Recheck: * --agent --dir fixtures/boundary --only m-7ab9ecb5780c7854 --operators boundary --output-dir _build/mooncram/boundary (glob)
Add --pbt-witness to look for distinguishing inputs.
Report: _build/mooncram/boundary/report.json
[1]

$ moonx moonbit-community/mootant/cmd/mootant --dir fixtures/basic --agent --file no-such-file --output-dir _build/mooncram/empty
empty | configured | selected 0/0 | killed 0 | survived 0 | timeout 0 | unviable 0
File filters: "no-such-file"
No viable mutants verified. Check filters, target and operators. For test-only changes reuse the original source selection.
Gate exit 1 | run mootant-run.* (glob)
Report: _build/mooncram/empty/report.json
[1]
```

## Reject invalid arguments before running a baseline

```mooncram moonbit-community/mootant
$ moonx moonbit-community/mootant/cmd/mootant --unknown
@STDOUT (empty)
@STDERR
mootant *: unknown argument: --unknown (try --help) (glob)
[2]

$ moonx moonbit-community/mootant/cmd/mootant --jobs 0
@STDOUT (empty)
@STDERR
mootant *: --jobs must be a positive integer (glob)
[2]

$ moonx moonbit-community/mootant/cmd/mootant --file --list --format json
@STDOUT
{"event":"error","run_id":"mootant-run.*","stage":"arguments","execution":"failed","publication":"not_published","exit_code":2,"error":"--file requires a value (use ./ for paths starting with '-')","unverified":\[\],"reason":"arguments_failed","log":null,"manifest":null,"diagnostic":null} (glob)
@STDERR
mootant *: --file requires a value (use ./ for paths starting with '-') (glob)
[2]
```
