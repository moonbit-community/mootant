# mootant's own verification harness

Choose the smallest check that can observe the behavior you changed.

- Use `moon test --target native` for unit tests, property tests and offline
  PR annotation validation.
- Use [mooncram](https://github.com/moonbit-community/mooncram) for command
  output, stream separation and exit codes. The executable packages are
  native. Run from the directory containing `moon.mod`.
- Use standalone `.mbtx` scripts for fresh workspaces, repeated invocations,
  JSON comparisons and checks that change the test suite between runs.

```sh
moonx moonbit-community/mooncram@0.1.3 check e2etests --color never
moonx moonbit-community/mooncram@0.1.3 test e2etests --target native --timeout-ms 120000 --color never
```

The [CLI examples](../e2etests/cli.md) match the stable parts of the help,
selection and recheck output. The [annotation examples](../e2etests/annotations.md)
check both success and rejected input. Review snapshot changes by hand.
The fixture source files and attested JSON use LF on all platforms because
mutation IDs use byte offsets and the digest covers the exact report bytes.

## Checks on pushes and pull requests

[Check](../.github/workflows/ci.yml) uses the stable MoonBit toolchain.
Linux, macOS and Windows run `moon check --target native --deny-warn` and
`moon test --target native`. Linux also runs the mooncram commands above and the following checks.

| Command | Coverage |
| --- | --- |
| `moon fmt --check` and `moon fmt --check scripts/*.mbtx` | Module and standalone script formatting |
| `moon info --target native` and `git diff --exit-code -- '*.mbti'` | Generated interfaces match the checkout |
| `moon test scripts/self_report.mbtx` and `moon test scripts/verify-boundary.mbtx` | Report validator tests |
| `moon test scripts/release-tag.mbtx` | Package name, numeric versions, existing Git tags, job dependencies, default branch and release commit |
| `moon run scripts/self_report.mbtx -- --self` | Basic fixture and report exports |
| `moon run scripts/verify-agent.mbtx` | Agent output, diagnostics, timeouts, test patch application and exact rechecks |
| `moon run scripts/verify-diff-selection.mbtx` | Diff selection and agreement with the preview |
| `moon run scripts/verify-semantic.mbtx` | Opt-in operators and detection after strengthening tests |
| `moon run scripts/verify-pbt.mbtx` | Amplification, controls and target isolation |
| `moon run scripts/verify-timeout.mbtx` | GNU timeout, the score gate and iteration |
| `moon package --list` | Package validation and file inventory |

The [manual release workflow](../.github/workflows/publish-native.yml) runs
the Mooncakes job and the four native builds in parallel, independently of
Check. Only the GitHub Release waits for both the registry upload and all four
builds. Publishing is the default. Select `dry_run` to validate the version
and build the binaries without publishing.
See [Publishing a release](../README.md#publishing-a-release).

## Test patch synthesis

- [The synthesis package](../internal/synthesis/plan.mbt) owns typed inputs,
  probe decoding, assertion selection and test-only diff generation. It has
  no dependencies on the scanner, process runner or filesystem. Run
  `moon test internal/synthesis --target native` to check these rules.
- [The type adapter](../cmd/mootant/synthesis_types.mbt) translates AST
  declarations into supported data shapes and checks controlled effects.
  QuickCheck keeps its own signature restrictions.
- [The input hints](../cmd/mootant/synthesis_hints.mbt) associate comparisons,
  masks, match arms and arithmetic operands with parameters. The
  [sampler](../internal/synthesis/domain.mbt) bounds the values and filters
  unusable inputs before rendering test code.
- [The CLI adapter](../cmd/mootant/synthesis.mbt) groups eligible survivors
  by function and replays candidate tests in disposable workspaces. It
  returns drafts separately from the original mutation verdicts.
- [Patch publication](../cmd/mootant/synthesis_report.mbt) runs after the
  input fingerprint check. It uses the existing generated-file ownership
  index and reports only the patches it could write.

The agent end-to-end check applies a shared patch inside a temporary
module, then verifies both original IDs against the new assertion.

## Self-mutation

The root `mootant.toml` is the checked-in self-verification config:

```toml
include = ["cmd/mootant/", "internal/source/", "internal/synthesis/", "mutation/"]
```

Run it with a generous per-command timeout (each mutant pays a `moon check`
plus `moon test` of the whole module, including the property suite):

```sh
moon run cmd/mootant -- --dir . --timeout 300 --json target/mootant-self.json
```

`--jobs <n>` parallelizes across warm per-worker workspaces, and `--iterate`
reuses KILLED/UNVIABLE verdicts from a previous `.mootant/report.json` so
repeated self-runs stay cheap.

For a smaller local check, run one comparison mutation.

```sh
moon run cmd/mootant -- --dir . --file cmd/mootant/fingerprint.mbt --operators comparison --timeout 300
```

### Survivors and the baseline

Expect some self-mutants to survive; that is the point of the exercise. When
triaging a self-run survivor, classify it rather than weakening operators or
hiding production files to reach green:

- **Equivalent mutant** — e.g. flipping an empty-input guard such as
  `if mutations.is_empty()`: the `cond → false` form only differs for modules
  without mutations, which the fixture sweep never produces. Document
  confirmed-equivalent survivors here.
- **Test gap** — the mutant changes observable behavior no test asserts on.
  Add a unit test or extend the CLI examples and report checks.
- **Unobservable** — purely cosmetic output mutations (progress counters,
  formatting) that no gate observes. Tolerable; document them here.

## Binary checks

`moon run scripts/self_report.mbtx -- --self` exercises `fixtures/basic` twice
with a private output directory. One JSON export goes into an existing
directory and the other into a new nested directory. Both must match the
canonical report and show six kills. The fixed fixture prevents recursive
self-mutation. Pass a report path instead of `--self` to check an existing
export.

The boundary fixture has four comparison sites. Only two existing tests
exercise equality. The agent check adds assertions on a private copy and
verifies that both previously surviving IDs are killed by the new test.
See the [development commands](../README.md#development) for running the
standalone boundary report validator.

The GNU timeout check requires `timeout` or `gtimeout` from GNU coreutils.
It runs a finite control and a hanging mutation twice with a 15-second
per-command timeout. Each run must score 50%, fail the 100% threshold and
report the test phase for the timeout. Only the finite kill is reusable.
The timeout and PBT scripts accept an optional prebuilt executable after
`--` and otherwise build `cmd/mootant` once.

## JSON report schema

Schema `4` records, per mutant: `id`, `path`, `line`, `column`, `offset`,
`end`, `group`, `visibility`, `original`, `replacement`, `outcome`,
`duration_ms`, `reused`, plus optional `packages`, `killed_by`, and
`attribution`. The report header carries `module`, `mootant_version`,
`moon_version`, `target`, baseline phase durations, `test_scope`, per-file
fingerprints, `skipped_files`, and `regressions`; the summary adds `reused`,
`kills_by_kind`, `property_only_kills`, and the public/private visibility
split. Target-aware classification adds `inactive_mutants` and
`inactive_files`, excluded from the mutation score. Optional PBT fields
record witnesses, skipped witnesses, amplified kills, and property files.
The input set carries a separate `files_version`. Version 1 includes
`*.mbt.md` doctests in the fingerprints and excludes unchanged generated
templates. Earlier reports without the version, even schema 4 reports, cannot
prove whether a since-deleted doctest killed a mutant. They are re-evaluated
once. Reuse checks the complete fingerprint set and toolchain once before
looking up individual identities. A different target, engine or test scope
invalidates reuse.

## PBT regression acceptance

`moon run scripts/verify-pbt.mbtx` checks amplified kill provenance, an
amplified pristine control, individual/combined flags, source and manifest
restoration, property live lists, and native/js/wasm/wasm-gc/all target isolation.
Amplification-derived verdicts are always rerun by `--iterate`, regardless of
factor. Amplification only rewrites qualified core QuickCheck imports visible
to each source/test/white-box scope. Bare names are conservatively left alone.
If the amplified original fails or times out, a warning identifies the mutant
and amplification leaves its original verdict unchanged. The target checks
need Node.js for the JS backend.

## Optional Python tools

The normal checks and release workflow use no Python commands. The platform-specific
process-tree probes in `scripts/darwin_timeout_smoke.py` and
`scripts/windows_smoke.py`, their Windows Job Object support and the
[proof companion](moonbit-verification-profile.md) still use Python.
