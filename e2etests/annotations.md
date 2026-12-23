# Offline PR annotations

Use the independently prepared manifest for a synthetic diff report. A cap
of one keeps the first warning in source order and records the omitted count.

```mooncram moonbit-community/mootant
#cwd(..)
$ moonx moonbit-community/mootant/scripts/pr_annotations --report scripts/tests/fixtures/pr_annotations/completed.json --manifest scripts/tests/fixtures/pr_annotations/trusted-completed.json --annotation-cap 1
@STDOUT
{
  "annotations": [
    {
      "annotation_level": "warning",
      "end_line": 2,
      "evidence": {
        "group": "arithmetic",
        "original": "+",
        "outcome": "SURVIVED",
        "replacement": "-"
      },
      "message": "The test oracle did not kill this mutant.",
      "mutant_id": "m-c742f68b57434bd4",
      "path": "example/calc.mbt",
      "rerun": {
        "mutant_id": "m-c742f68b57434bd4",
        "strategy": "repeat-original-invocation-and-locate-id"
      },
      "start_line": 2,
      "title": "Mootant SURVIVED"
    }
  ],
  "report_sha256": "9bfc9c8422122f215772d45a5ca509a074ff8140612c63d4933a87f3ee775d3e",
  "run_id": "mootant-run-fixture",
  "selection": {
    "classified": 4,
    "diff": {
      "fingerprint": "b880947d6b35da72",
      "fingerprint_algorithm": "fnv1a64-v1",
      "validation": "represented-new-side-v1"
    },
    "diff_excluded": 2,
    "discovered": 7,
    "scope": "diff",
    "selected": 4,
    "shard": null,
    "shard_excluded": 0,
    "target_inactive": 1,
    "version": 1
  },
  "summary": {
    "annotation_cap": 1,
    "eligible": 2,
    "emitted": 1,
    "omitted": 1,
    "truncated": true
  },
  "target": "native",
  "test_scope": "module",
  "version": 1
}
@STDERR (empty)
```

A failed invocation with a leftover report must produce no annotations.
Invalid arguments also keep stdout empty.

```mooncram moonbit-community/mootant
#cwd(..)
$ moonx moonbit-community/mootant/scripts/pr_annotations --report scripts/tests/fixtures/pr_annotations/completed.json --manifest scripts/tests/fixtures/pr_annotations/trusted-setup-failure.json --annotation-cap 5
@STDOUT (empty)
@STDERR
pr_annotations: current invocation did not complete
[2]

$ moonx moonbit-community/mootant/scripts/pr_annotations --report missing --manifest missing --annotation-cap -1
@STDOUT (empty)
@STDERR
pr_annotations: invalid annotation cap
[2]
```
