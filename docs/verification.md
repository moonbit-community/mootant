# mootant's own verification harness

mootant verifies itself with the same machinery it applies to other projects,
plus property-based tests and an end-to-end binary check:

1. **Unit tests** (`*_wbtest.mbt`) — deterministic behavior checks.
2. **Official QuickCheck PBT** (`*_pbt_wbtest.mbt`) —
   `moonbitlang/core/quickcheck` `@quickcheck.check` properties over pure
   invariants: fingerprints and identity tuples, kill attribution, regression
   templates, UTF-8 boundary construction, mutation application, mutation
   discovery, path filtering, and config round-tripping. The property suite is
   imported `for "wbtest"` only, so production builds never depend on it.
3. **Mutation testing** — mootant runs itself (see *Self-mutation* below).
4. **`scripts/self_e2e.sh`** — black-box check of the built binary's JSON
   report (see *Binary e2e* below).

## Checks on pushes and pull requests

[Check](../.github/workflows/ci.yml) uses the stable MoonBit toolchain.
Linux, macOS and Windows run `moon check --target native --deny-warn` and
`moon test --target native`. Linux also runs the following checks.

| Command | Coverage |
| --- | --- |
| `moon fmt --check` and `moon fmt --check scripts/*.mbtx` | Module and standalone script formatting |
| `moon info --target native` and `git diff --exit-code -- '*.mbti'` | Generated interfaces match the checkout |
| `moon test scripts/self_report.mbtx` and `moon test scripts/verify-boundary.mbtx` | Report validator tests |
| `sh scripts/self_e2e.sh` | Basic fixture and report paths |
| `moon run scripts/verify-agent.mbtx` | Agent output, diagnostics, timeouts and exact rechecks |
| `moon run scripts/verify-diff-selection.mbtx` | Diff selection and agreement with the preview |
| `moon run scripts/verify-semantic.mbtx` | Opt-in operators and detection after strengthening tests |
| `moon package --list` | Package validation and file inventory |

The [manual release workflow](../.github/workflows/publish-native.yml) calls
the same Check workflow before building four release binaries. Each binary
must report the manifest version and pass the basic fixture on its own
platform. See [Publishing a release](../README.md#publishing-a-release).

## Self-mutation

The root `mootant.toml` is the checked-in self-verification config:

```toml
include = ["cmd/mootant/", "internal/source/", "mutation/"]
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
  Add coverage in `*_wbtest.mbt` (or extend `scripts/self_e2e.sh` assertions
  for binary-level behavior) rather than excluding the file.
- **Unobservable** — purely cosmetic output mutations (progress counters,
  formatting) that no gate observes. Tolerable; document them here.

## Binary e2e

`scripts/self_e2e.sh` runs `moon run cmd/mootant` against `fixtures/basic`
and validates the JSON report with `scripts/self_report.mbtx` (schema, six
fixture mutants, zero survivors/timeouts/unviables). It catches defects unit
tests miss — a binary that exits successfully but produces a wrong report
fails the assertions. This E2E uses only MoonBit and POSIX shell, not Python.
Run `moon test scripts/self_report.mbtx` to test the standalone MoonBit report
validator independently.

The opt-in `boundary` group has its own binary check. `fixtures/boundary`
declares four comparisons: two are tested strictly around the threshold and
two exactly at it, so under `--operators boundary` the equality-only mutants of
the first pair survive and the second pair are killed. The agent test exercises
that workflow on a temporary copy. To run the standalone boundary validator
against a report, use the [development commands](../README.md#development).

The self-verification script runs the fixture sweep twice with different `--json` targets so
both `mkdir` flag mutants in report writing stay reachable: the first report
lands in an existing directory (a dropped `allow_exist=true` fails), the
second in a nested non-existent directory (a dropped `recursive=true` fails).

Because the script targets the *current* working directory's binary, running
it inside a mutated workspace — as a custom gate command once per-mutant
command gates exist — rebuilds and exercises the *mutated* binary. The
fixture path is hard-coded inside the script and the inner run uses the
default `check`/`test` classification, so self-mutation cannot recurse.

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

`python3 scripts/pbt_acceptance.py` checks amplified kill provenance, an
amplified pristine control, individual/combined flags, source and manifest
restoration, property live lists, and native/js/wasm/wasm-gc/all target isolation.
Amplification-derived verdicts are always rerun by `--iterate`, regardless of
factor. Amplification only rewrites qualified core QuickCheck imports visible
to each source/test/white-box scope. Bare names are conservatively left alone.
If the amplified original fails or times out, a warning identifies the mutant
and amplification leaves its original verdict unchanged.
