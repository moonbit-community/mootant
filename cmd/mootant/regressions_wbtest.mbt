///|
fn regression_property_kill(counterexample : String?) -> Kill {
  {
    pkg: "fixture/pkg",
    filename: "lib_test.mbt",
    index: 2,
    test_name: "prop involution",
    kind: Property,
    counterexample,
  }
}

///|
fn regression_result(
  outcome : Outcome,
  kills : Array[Kill]?,
  replacement : String,
) -> MutationResult {
  {
    mutation: { ..report_test_mutation("lib.mbt"), replacement, },
    outcome,
    duration_ms: 1L,
    reused: false,
    packages: None,
    kills,
    witness: None,
    witness_skipped: None,
    amplified: None,
  }
}

///|
test "counterexample_kills keeps only property kills with an example" {
  let property = regression_property_kill(Some("0"))
  let no_example = regression_property_kill(None)
  let assertion = { ..regression_property_kill(None), kind: Assertion, }
  let snapshot = { ..regression_property_kill(None), kind: Snapshot, }
  let result = regression_result(
    Killed,
    Some([property, no_example, assertion, snapshot]),
    "b",
  )
  let kills = counterexample_kills(result)
  assert_eq(kills.length(), 1)
  assert_eq(kills[0].test_name, "prop involution")
  // A kill whose attribution was unavailable has nothing to templatize,
  // and non-KILLED outcomes never emit templates.
  assert_eq(
    counterexample_kills(regression_result(Killed, None, "b")).length(),
    0,
  )
  assert_eq(
    counterexample_kills(regression_result(Survived, Some([property]), "b")).length(),
    0,
  )
}

///|
test "regression template records kill, counterexample, and mutant" {
  let result = regression_result(
    Killed,
    Some([regression_property_kill(Some("(0, -1)"))]),
    "b",
  )
  let id = mutation_id(result.mutation)
  guard regression_source(result) is Some(source) else {
    fail("expected a template for a counterexample kill")
  }
  assert_true(source.has_prefix("// mootant regression template"))
  assert_true(source.contains("test \"mootant regression \{id}-1\""))
  assert_true(source.contains("`prop involution`"))
  assert_true(source.contains("fixture/pkg/lib_test.mbt, index 2"))
  assert_true(source.contains("lib.mbt:1:1"))
  assert_true(source.contains("`a` -> `b`"))
  assert_true(source.contains("  //   (0, -1)\n"))
}

///|
test "non-counterexample kills produce no template" {
  let no_example = regression_result(
    Killed,
    Some([regression_property_kill(None)]),
    "b",
  )
  inspect(regression_source(no_example) is None, content="true")
  let assertion_only = regression_result(
    Killed,
    Some([{ ..regression_property_kill(Some("0")), kind: Assertion, }]),
    "b",
  )
  inspect(regression_source(assertion_only) is None, content="true")
}

///|
async test "regressions list only emitted templates in report order" {
  let killed = regression_result(
    Killed,
    Some([regression_property_kill(Some("0"))]),
    "b",
  )
  let other = regression_result(
    Killed,
    Some([regression_property_kill(Some("1"))]),
    "c",
  )
  let survived = regression_result(
    Survived,
    Some([regression_property_kill(Some("2"))]),
    "d",
  )
  let dir = @fs.tmpdir(prefix="mootant-regressions")
  defer @fs.rmdir(dir, recursive=true)
  let paths = write_regression_templates(dir, [killed, survived, other])
  assert_eq(
    paths,
    [killed, other].map(r => "regressions/\{mutation_id(r.mutation)}.mbt"),
  )
  write_file(path_join(dir, paths[0]), "manually edited")
  assert_eq(write_regression_templates(dir, [killed, other]), [paths[1]])
  assert_eq(@fs.read_file(path_join(dir, paths[0])).text(), "manually edited")
}

///|
async test "write_regression_templates writes and sweeps" {
  let temp = @fs.tmpdir(prefix="mootant-test")
  @async.with_task_group(group => {
    group.add_defer(() => @fs.rmdir(temp, recursive=true))
    let killed = regression_result(
      Killed,
      Some([regression_property_kill(Some("0"))]),
      "b",
    )
    assert_eq(write_regression_templates(temp, [killed]).length(), 1)
    let name = mutation_id(killed.mutation) + ".mbt"
    let path = path_join(temp, "regressions/" + name)
    assert_true(@fs.exists(path))
    // Neither a suffix nor a mutant-shaped name grants ownership.
    let stale = path_join(temp, "regressions/m-stale.mbt")
    let keep = path_join(temp, "regressions/notes.txt")
    write_file(stale, "// stale\n")
    write_file(keep, "notes\n")
    assert_eq(write_regression_templates(temp, [killed]).length(), 1)
    assert_true(@fs.exists(stale))
    assert_true(@fs.exists(keep))
    let manual = path_join(temp, "regressions/manual.mbt")
    write_file(manual, "handwritten")
    // A run with no qualifying kill sweeps only unchanged generated files.
    assert_eq(write_regression_templates(temp, []), [])
    assert_true(!@fs.exists(path))
    assert_eq(@fs.read_file(manual).text(), "handwritten")
  })
}

///|
test "build_report carries the regressions field" {
  let report = build_report(
    "module/root",
    None,
    {
      baseline_duration_ms: 0L,
      baseline_check_ms: 0L,
      baseline_test_ms: 0L,
      results: [],
      scope: "module",
      inactive: [],
      properties: None,
      synthesis: None,
    },
    [],
    Map([]),
    regressions=["regressions/m-abc.mbt"],
  )
  let output = @json.to_json(report).stringify()
  assert_true(output.contains("\"regressions\":[\"regressions/m-abc.mbt\"]"))
}
