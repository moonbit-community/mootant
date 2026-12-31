///|
async fn fixture(name : String) -> Bytes {
  for root in ["scripts/tests", "../tests", "tests"] {
    let path = root + "/fixtures/pr_annotations/" + name + ".json"
    if @fs.exists(path) {
      return @fs.read_file(path).binary()
    }
  }
  fail("cannot locate annotation fixture " + name)
}

///|
fn rejected(f : () -> Unit raise) -> Bool {
  try {
    f()
    false
  } catch {
    Invalid(_) => true
    _ => false
  }
}

///|
async test "the checked-in digest authenticates the exact report bytes" {
  let raw = fixture("completed")
  let expected = manifest(decode(fixture("trusted-completed")))
  assert_eq(report_digest(raw), expected.digest)
  let modified = @utf8.encode(@utf8.decode(raw) + " ")
  assert_true(rejected(() => ignore(annotations(modified, expected, 10))))
  let first = annotations(raw, expected, 10)
  assert_eq(first.stringify(), annotations(raw, expected, 10).stringify())
  assert_true(
    first
    is {
      "run_id": "mootant-run-fixture",
      "selection": { "scope": "diff", "classified": 4, .. },
      "annotations": [
        {
          "path": "example/calc.mbt",
          "start_line": 2,
          "end_line": 2,
          "mutant_id": "m-c742f68b57434bd4",
          "evidence": {
            "outcome": "SURVIVED",
            "group": "arithmetic",
            "original": "+",
            "replacement": "-",
            ..
          },
          "rerun": {
            "strategy": "repeat-original-invocation-and-locate-id",
            "mutant_id": "m-c742f68b57434bd4",
            ..
          },
          ..
        },
        {
          "start_line": 4,
          "evidence": { "outcome": "TIMEOUT", .. },
          "message": String(message),
          ..
        },
      ],
      ..
    } &&
    message.contains("timeout"),
  )
}

///|
async test "sort before capping, including zero and limits above the total" {
  let raw = fixture("completed")
  let expected = manifest(decode(fixture("trusted-completed")))
  for cap in [0, 1, 2, 10] {
    let n = if cap < 2 { cap } else { 2 }
    guard annotations(raw, expected, cap)
      is { "annotations": Array(items), "summary": Object(summary), .. } else {
      fail("incorrect output shape")
    }
    assert_eq(items.length(), n)
    assert_eq(count(summary, "eligible"), 2)
    assert_eq(count(summary, "emitted"), n)
    assert_eq(count(summary, "omitted"), 2 - n)
    assert_eq(count(summary, "annotation_cap"), cap)
    assert_eq(summary["truncated"], Json(n < 2))
    if n > 0 {
      assert_true(items[0] is { "start_line": 2, .. })
    }
  }
  assert_true(rejected(() => ignore(annotations(raw, expected, -1))))
  for bad in ["-1", "2147483648", "true", "1.0", ""] {
    assert_true(
      rejected(() => {
        ignore(
          parse_options([
            "pr_annotations", "--manifest", "m", "--report", "r", "--annotation-cap",
            bad,
          ]),
        )
      }),
    )
  }
}

///|
async test "all semantic group names participate in mutant identity" {
  let report = decode(fixture("completed"))
  let files = fingerprints(report)
  guard array_field(report, "mutants")[0] is Object(row) else {
    fail("missing row")
  }
  for
    group in [
      "projection", "algebraic", "adt", "unshare", "callback", "overshoot", "schedule",
      "force", "representative", "bitwise", "shift", "modulo", "negation",
    ] {
    row["group"] = Json(group)
    row["id"] = Json(identity_id("calc.mbt", 78, 79, "+", "-", group))
    assert_eq(validate_row(row, files).group, group)
  }
}

///|
async test "missing manifest fields and unsuccessful invocations are rejected" {
  let original = decode(fixture("trusted-completed"))
  for key in original.keys() {
    let fields = original.copy()
    fields.remove(key)
    assert_true(rejected(() => ignore(manifest(fields))))
  }
  for code in ["2", "-15", "124", "null", "true", "1.0"] {
    let fields = original.copy()
    fields["exit_code"] = @json.parse(code, preserve_number_repr=true)
    assert_true(rejected(() => ignore(manifest(fields))))
  }
}

///|
async test "stale provenance cannot attest the current run" {
  let raw = fixture("completed")
  let trusted = fixture("trusted-completed")
  for
    (key, value) in [
      ("run_id", "older"),
      ("module", "/another"),
      ("target", "wasm"),
      ("test_scope", "affected"),
    ] {
    let fields = decode(trusted)
    fields[key] = Json(value)
    assert_true(rejected(() => ignore(annotations(raw, manifest(fields), 10))))
  }
  for kind in ["files", "selected_lines", "fingerprint", "counts"] {
    let fields = decode(trusted)
    let selection = object_field(fields, "selection")
    match kind {
      "files" =>
        object_field(fields, "files")["calc_test.mbt"] = "0000000000000000"
      "selected_lines" =>
        object_field(fields, "selected_lines")["m-c742f68b57434bd4"] = 3
      "fingerprint" =>
        object_field(selection, "diff")["fingerprint"] = "0000000000000000"
      _ => {
        selection["discovered"] = 8
        selection["diff_excluded"] = 3
      }
    }
    let altered = manifest(fields)
    assert_true(rejected(() => ignore(annotations(raw, altered, 10))))
  }
}

///|
async test "only complete diff runs with explicit target and null diagnostics qualify" {
  let raw = fixture("completed")
  let expected = manifest(decode(fixture("trusted-completed")))
  for state in ["partial", "setup_error", "unknown", "cancelled"] {
    let report = decode(raw)
    report["execution"] = Json(state)
    assert_true(rejected(() => ignore(verify_report(report, expected))))
  }
  for key in ["target", "diagnostics", "inactive_files", "skipped_files"] {
    let report = decode(raw)
    report.remove(key)
    assert_true(rejected(() => ignore(verify_report(report, expected))))
  }
  for
    (key, value) in [
      ("scope", "\"configured\""),
      ("scope", "\"ids\""),
      ("shard", "{}"),
      ("classified", "3"),
      ("discovered", "90"),
      ("target_inactive", "true"),
      ("extra", "null"),
    ] {
    let report = decode(raw)
    object_field(report, "selection")[key] = @json.parse(value)
    assert_true(rejected(() => ignore(verify_report(report, expected))))
  }
  for
    (key, value) in [
      ("diagnostics", "{}"),
      ("skipped_files", "[{}]"),
      ("inactive_mutants", "true"),
      ("inactive_files", "[\"calc.mbt\"]"),
      ("inactive_files", "[\"idle.mbt\",\"idle.mbt\"]"),
    ] {
    let report = decode(raw)
    report[key] = @json.parse(value)
    assert_true(rejected(() => ignore(verify_report(report, expected))))
  }
}

///|
async test "path punctuation is preserved and unsafe components are rejected everywhere" {
  let fields = decode(fixture("trusted-completed"))
  let report = decode(fixture("completed"))
  let prefix = "examples/demo./set: \"a\" <b>|*? "
  fields["module_prefix"] = Json(prefix)
  for doc in [fields, report] {
    object_field(doc, "files")["scratch?/helper.mbt"] = "0000000000000000"
  }
  let raw = @utf8.encode(Json::object(report).stringify())
  fields["report_sha256"] = Json(report_digest(raw))
  assert_true(
    annotations(raw, manifest(fields), 1)
    is { "annotations": [{ "path": String(path), .. }], .. } &&
    path == prefix + "/calc.mbt",
  )
  let expected = manifest(fields)
  for
    path in [
      "../calc.mbt", "dir/../../calc.mbt", "/calc.mbt", "C:/calc.mbt", "C:calc.mbt",
      "dir\\calc.mbt", "//server/calc.mbt", "dir//calc.mbt", "\\\\server\\calc.mbt",
      "dir/", ".", "..", "./calc.mbt", "dir/./calc.mbt", "dir/.Git/calc.mbt", "dir/calc.mbt\u{0}",
      "dir/calc\n.mbt", "dir/calc\u{7F}.mbt", "dir/calc\u{85}.mbt", "x\u{202e}.mbt",
      "x\u{2028}.mbt",
    ] {
    fields["module_prefix"] = Json(path)
    assert_true(rejected(() => ignore(manifest(fields))))
    guard array_field(report, "mutants")[0] is Object(row) else {
      fail("missing row")
    }
    row["path"] = Json(path)
    assert_true(rejected(() => ignore(verify_report(report, expected))))
  }
  object_field(report, "files")["../extra.mbt"] = "0000000000000000"
  assert_true(rejected(() => ignore(fingerprints(report))))
}

///|
async test "even a zero cap checks hidden rows and strict integer syntax" {
  let raw = fixture("completed")
  let expected = manifest(decode(fixture("trusted-completed")))
  for
    (key, value) in [
      ("line", "0"),
      ("line", "-1"),
      ("line", "2147483648"),
      ("line", "200"),
      ("line", "4.0"),
      ("line", "4e0"),
      ("line", "true"),
      ("column", "0"),
      ("id", "\"m-bad\""),
      ("id", "\"m-0000000000000000\""),
      ("outcome", "\"SKIPPED\""),
      ("outcome", "[]"),
      ("group", "\"unknown\""),
      ("original", "\"*\""),
      ("end", "78"),
      ("duration_ms", "\"9223372036854775808\""),
      ("killed_by", "[]"),
      ("reused", "1"),
    ] {
    let report = decode(raw)
    guard array_field(report, "mutants")[0] is Object(row) else {
      fail("missing row")
    }
    row[key] = @json.parse(value, preserve_number_repr=true)
    let altered = @utf8.encode(Json::object(report).stringify())
    let bound = { ..expected, digest: report_digest(altered), }
    assert_true(rejected(() => ignore(annotations(altered, bound, 0))))
  }
}

///|
async test "row counts, outcome buckets, scores and attribution must reconcile" {
  let raw = fixture("completed")
  let expected = manifest(decode(fixture("trusted-completed")))
  for
    key in [
      "duplicate", "missing", "timeout", "score", "survived", "reused", "property",
      "mutants", "property_only_kills",
    ] {
    let report = decode(raw)
    let rows = array_field(report, "mutants")
    let summary = object_field(report, "summary")
    match key {
      "duplicate" => rows[0] = rows[1]
      "missing" => ignore(rows.pop())
      "property" => object_field(summary, "kills_by_kind")[key] = 1
      "mutants" => object_field(summary, "score_public")[key] = false
      "timeout" => summary[key] = 0
      "reused" | "property_only_kills" => summary[key] = 1
      _ => summary[key] = true
    }
    assert_true(rejected(() => ignore(verify_report(report, expected))))
  }
}

///|
async test "a validated empty scope emits no warnings" {
  let report = decode(fixture("completed"))
  let fields = decode(fixture("trusted-completed"))
  report["mutants"] = []
  let selection = object_field(report, "selection")
  selection["selected"] = 0
  selection["classified"] = 0
  selection["discovered"] = 3
  fields["selection"] = Json::object(selection)
  fields["selected_lines"] = Json::empty_object()
  let summary = object_field(report, "summary")
  for key in ["killed", "survived", "timeout", "unviable"] {
    summary[key] = 0
  }
  summary["score"] = 100
  summary["score_public"] = summary["score_private"]
  let raw = @utf8.encode(Json::object(report).stringify())
  fields["report_sha256"] = Json(report_digest(raw))
  assert_true(
    annotations(raw, manifest(fields), 5)
    is {
      "annotations": [],
      "selection": { "scope": "diff", "selected": 0, .. },
      "summary": { "truncated": false, .. },
      ..
    },
  )
}

///|
async test "explicit null target and attributed property kill" {
  let fields = decode(fixture("trusted-completed"))
  let report = decode(fixture("completed"))
  for doc in [fields, report] {
    doc["target"] = Json::null()
    let selection = object_field(doc, "selection")
    selection["discovered"] = 6
    selection["target_inactive"] = 0
  }
  report["inactive_files"] = []
  report["inactive_mutants"] = 0
  guard array_field(report, "mutants")[2] is Object(killed) else {
    fail("missing row")
  }
  killed.remove("attribution")
  killed["killed_by"] = [{ "kind": "Property", "test_name": "property" }]
  let summary = object_field(report, "summary")
  object_field(summary, "kills_by_kind")["property"] = 1
  summary["property_only_kills"] = 1
  let expected = manifest(fields)
  assert_eq(verify_report(report, expected).length(), 2)
  report.remove("target")
  assert_true(rejected(() => ignore(verify_report(report, expected))))
}

///|
test "malformed, duplicate, non-finite and non-object JSON inputs fail" {
  for
    raw in [
      b"{\"schema\":4", b"{\"schema\":4,\"schema\":3}", b"{\"score\":NaN}", b"[]",
      b"\xFF",
    ] {
    assert_true((Some(decode(raw)) catch { _ => None }) is None)
  }
}
