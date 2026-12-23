# Offline PR annotations

The native MoonBit package `scripts/pr_annotations` converts a completed
mootant schema-4 `--in-diff` report into JSON. Run it from the repository
root with the checked-in synthetic fixtures.

```sh
moon run scripts/pr_annotations -- \
  --report scripts/tests/fixtures/pr_annotations/completed.json \
  --manifest scripts/tests/fixtures/pr_annotations/trusted-completed.json \
  --annotation-cap 10
```

Run `moon test --target native scripts/pr_annotations` for the validator tests.
The [CLI examples](../e2etests/annotations.md) check the output streams and exit codes.

The CLI writes one JSON object to stdout on success. An input or validation
error exits 2 with a diagnostic on stderr and empty stdout. The explicit cap
can be zero. The generator validates the full report before capping output.
Only `SURVIVED` and `TIMEOUT` yield warnings, ordered by path, line, and mutant
ID. The summary gives eligible, emitted, and omitted counts. The selection
counts describe the completed diff scope, including when that scope is empty.
Runs with skipped source files and reports in configured or sharded scope
are outside this slice. Interrupted runs have no annotation or progress
output.

Annotations contain repository-relative paths, one-based lines, mutant IDs,
and structured verdict and edit evidence. Paths use logical POSIX syntax
with `/` separators. Punctuation and trailing periods or spaces in names are
preserved. Absolute, drive-qualified, and UNC paths are rejected, as are
backslashes, control characters, and empty, `.`, `..`, or `.git` components
(`.git` is matched case-insensitively). Treat paths and edit text as data
when rendering them in another system. The CLI makes no network requests.

## Trusted caller manifest, version 1

Supply a manifest from a trusted runner or an independent attestation for
the **current** invocation. The report and manifest are separate inputs.
[The example manifest](../scripts/tests/fixtures/pr_annotations/trusted-completed.json)
shows the exact JSON shape.

| Field | Expected value and origin |
| --- | --- |
| `version` | Integer `1`, the manifest format version. |
| `exit_code` | Current mootant process status observed by the caller. Both `0` and `1` can represent a completed run. Setup or baseline failure yields `2`. Signals, cancellation, and budget interruption also invalidate the handoff. |
| `run_id` | Producer-assigned ID from an independent trusted observation of the current invocation. |
| `module`, `module_prefix` | Resolved module directory as reported by mootant, and its checked-out repository-relative prefix from the caller. Use an empty prefix for a root module. |
| `target`, `test_scope` | Expected target (required in both manifest and report, explicit `null` for the default; an omitted report target is rejected) and effective oracle scope (`module` or `affected`). |
| `files` | Complete module-relative FNV-1a-64 fingerprint map of the expected source, tests, configuration and manifests, using the producer's file inventory rules. |
| `selection` | Expected schema-4 version-1 diff selection object. Include the fingerprint of the exact raw diff bytes, validation dialect, and all counts. |
| `selected_lines` | Independently expected mapping of every selected mutant ID to its one-based source line, from the same inputs and selection. `--in-diff … --list` exposes the active IDs and positions. |
| `report_sha256` | SHA-256 of the exact bytes bound to the invocation at the trusted artifact handoff. |

Use a fresh artifact destination for each invocation. Record the actual exit
status and bind the manifest to that invocation, even on failure. A manifest
with just `version` and the observed failure status is sufficient for the CLI to
reject a leftover report. The caller must establish the checkout, diff, and
selection expectations independently of the candidate report. Do not copy
fields from the candidate or hash it after the fact to make it pass. The
producer's FNV fingerprints detect ordinary changes. SHA-256 binds the bytes
to the trusted manifest. The CLI depends on the caller for manifest freshness
and authenticity, and for associating the fingerprints with the intended PR
inputs. Replaying an old report and its old trusted manifest together defeats
that assumption.

The checkout CLI emits its run ID in the JSONL start event and stores it in
`last-run.json`. A trusted caller must still bind the invocation, checkout,
selection and exact report bytes independently. The offline validator accepts
only completed diff reports with null diagnostics.

## Rechecking a warning

Use `--only <ID>` with the matching module and target to rediscover one
mutation and run fresh tests. For comparable PR selection counts, repeat the
original diff run with the same options. An ID includes byte offsets and can
change after a source edit. A missing ID remains unverified. See the
[agent CLI guide](agent-cli.md) for rechecking a saved report.
