///|
test "CLI flags have explicit values and unambiguous report destinations" {
  let config = parse_args([
    "turtles", "--only", "m-0000000000000001,m-0000000000000002", "--only", "m-0000000000000001",
    "--agent", "--retain-logs", "--file", "first", "--file", "second", "--json",
    "-",
  ])
  assert_true(config.agent && config.retain_logs && config.format == JsonOutput)
  assert_eq(config.only, ["m-0000000000000001", "m-0000000000000002"])
  assert_eq(config.file_filters, ["first", "second"])
  assert_true(config.json_report is None)
  for
    args in [
      ["--file", "--list"],
      ["--target", "--agent"],
      ["--json", "--list"],
      ["--output-dir", "--agent"],
      ["--only", "invalid"],
      ["--format", "yaml"],
      ["--format", "jsonl", "--json", "-"],
      ["--only", "m-0000000000000001", "--rerun-survivors"],
      ["--from-report", "x"],
      ["--rerun-survivors", "--in-diff", "x"],
    ] {
    assert_true(parse_args_fails(["turtles"] + args))
  }
  assert_true(
    requested_format(["turtles", "--bad", "--format", "jsonl"]) == JsonLines,
  )
}

///|
test "verification distinguishes empty, incomplete and nonviable selections" {
  assert_eq(verification_status([], []), "empty")
  assert_eq(
    verification_status([verdict(report_test_mutation("a"), Unviable)], []),
    "no_viable",
  )
  assert_eq(verification_status([report_test_result(Killed)], []), "passed")
  assert_eq(verification_status([report_test_result(Timeout)], []), "attention")
  assert_eq(
    verification_status([], [{ path: "a", error: "parse", }]),
    "incomplete",
  )
}

///|
test "targeted rechecks reject missing and duplicate identities" {
  let m = report_test_mutation("a.mbt")
  let id = mutation_id(m)
  let config = parse_args(["turtles", "--only", id])
  let log = RunJournal::new("test", "out", config)
  let request : Recheck = {
    ids: [id],
    prior: Map([]),
    files: None,
    source_run_id: None,
    groups: [Comparison],
    target: None,
  }
  assert_true(select_recheck([m], request, log) == [m])
  for mutations in [[], [m, m], [{ ..m, start: 3, end: 4, }]] {
    assert_true(
      (Some(select_recheck(mutations, request, log)) catch { _ => None })
      is None,
    )
    assert_eq(log.unverified, [id])
  }
}

///|
test "report JSON uses scalars for optional values and keeps requested scope" {
  assert_eq(nullable(Some(1)).stringify(), "1")
  assert_eq(nullable((None : String?)).stringify(), "null")
  let selection = selection_info(5, 0, None, true, 2, 0, 2)
  assert_true(
    Json(selection) is { "scope": "ids", "id_excluded": Number(3.0, ..), .. },
  )
  let inputs = recheck_argv(
    parse_args([
      "turtles", "--dir", "sample a's", "--target", "js", "--no-schemata", "--pbt-witness",
    ]),
    report_test_mutation("math.mbt"),
  )
  let args = parse_args(inputs)
  assert_eq(args.dir, "sample a's")
  assert_eq(args.target, Some("js"))
  assert_true(!args.schemata && args.pbt_witness)
  assert_eq(quote_argument(args.dir), "'sample a'\\''s'")
}

///|
async test "diagnostics bound raw logs without changing command input" {
  let dir = @fs.tmpdir(prefix="turtles-journal")
  defer @async.protect_from_cancel(() => force_rmdir(dir))
  let source = path_join(dir, "input")
  let log = RunJournal::new(
    "bounded",
    dir,
    parse_args(["turtles", "--retain-logs"]),
  )
  let bytes = @utf8.encode("x".repeat(1048577))
  @fs.write_file(source, bytes)
  log.remaining = 1048578
  for _ in 0..<3 {
    log.capture(
      source,
      "mutant-test",
      Some("m-0000000000000001"),
      "moon",
      ["test"],
      "timeout",
      99L,
      Some(99),
    )
  }
  assert_true(
    log.commands[0]
    is {
      "truncation": "per-command-limit",
      "retained_bytes": Number(1048576.0, ..),
      ..
    },
  )
  assert_true(
    log.commands[1]
    is { "truncation": "run-limit", "retained_bytes": Number(2.0, ..), .. },
  )
  assert_true(
    log.commands[2] is { "log": Null, "attempt": Number(3.0, ..), .. },
  )
  assert_eq(@fs.read_file(source).binary(), bytes)
  assert_eq(@fs.file_size(path_join(dir, "runs/bounded/logs/2.log")), 2L)
}
