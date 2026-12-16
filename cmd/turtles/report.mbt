///|
/// Additive attribution fields: KILLED mutants carry the structured
/// failure records that caught them. `attribution: "unavailable"` marks
/// a kill where the oracle emitted nothing parseable (older moon,
/// crashed test binary, abort before tests ran) — the verdict still
/// stands on the exit status alone.
fn json_mutation(result : MutationResult) -> JsonMutation {
  let (killed_by, attribution) = match (result.outcome, result.kills) {
    (Killed, Some(kills)) => (Some(kills), None)
    (Killed, None) => (Some([]), Some("unavailable"))
    _ => (None, None)
  }
  {
    id: mutation_id(result.mutation),
    path: result.mutation.path,
    line: result.mutation.line,
    column: result.mutation.column,
    offset: result.mutation.start,
    end: result.mutation.end,
    group: operator_group_name(result.mutation.group),
    visibility: visibility_name(result.mutation.visibility),
    original: result.mutation.original,
    replacement: result.mutation.replacement,
    outcome: outcome_name(result.outcome),
    duration_ms: result.duration_ms,
    reused: result.reused,
    packages: result.packages,
    killed_by,
    attribution,
    witness: result.witness,
    witness_skipped: result.witness_skipped,
    amplified: result.amplified,
  }
}

///|
/// Sorted module-relative paths holding at least one target-inactive
/// mutant — the report's `inactive_files`, and the console detail line.
fn unique_sorted_paths(mutants : Array[Mutation]) -> Array[String] {
  let seen : Map[String, Bool] = Map([])
  for mutation in mutants {
    seen[mutation.path] = true
  }
  let files : Array[String] = []
  for file, _ in seen {
    files.push(file)
  }
  files.sort()
  files
}

///|
fn build_report(
  root : String,
  moon_version : String?,
  baseline_duration_ms : Int64,
  baseline_check_ms : Int64,
  baseline_test_ms : Int64,
  test_scope : String,
  results : Array[MutationResult],
  skipped : Array[SkippedFile],
  files : Map[String, String],
  regressions~ : Array[String] = [],
  target~ : String? = None,
  inactive~ : Array[Mutation] = [],
  properties~ : Array[String]? = None,
  run_id~ : String = "test-run",
  discovered~ : Int32? = None,
  diff_excluded~ : Int32 = 0,
  diff_metadata~ : JsonDiffSelection? = None,
  mutation_engine~ : String = "per-mutant",
) -> JsonReport {
  {
    schema: 4,
    execution: "completed",
    mutation_engine,
    run_id,
    diagnostics: Json::null(),
    selection: {
      version: 1,
      scope: if diff_metadata is Some(_) {
        "diff"
      } else {
        "configured"
      },
      discovered: discovered.unwrap_or(
        results.length() + inactive.length() + diff_excluded,
      ),
      diff_excluded,
      target_inactive: inactive.length(),
      shard_excluded: 0,
      selected: results.length(),
      classified: results.length(),
      diff: match diff_metadata {
        Some(value) => @json.to_json(value)
        None => Json::null()
      },
      shard: Json::null(),
    },
    module_path: root,
    turtles_version,
    moon_version,
    target: match target {
      Some(value) => Json::string(value)
      None => Json::null()
    },
    inactive_mutants: inactive.length(),
    inactive_files: unique_sorted_paths(inactive),
    baseline_duration_ms,
    baseline_check_ms: Some(baseline_check_ms),
    baseline_test_ms: Some(baseline_test_ms),
    test_scope,
    mutants: results.map(json_mutation),
    summary: summarize(results),
    skipped_files: skipped,
    files_version: fingerprint_set_version,
    files: Some(files),
    regressions,
    properties,
  }
}

///|
/// Write `report.json` plus a `survivors/<id>.diff` unified hunk for every
/// survived or timed-out mutant — the artifact that makes an unresolved
/// verdict immediately actionable. Stale diffs from an earlier run are
/// removed so the directory only ever shows mutants the current run
/// produced. The `*` self-ignore is written only for the default
/// `.turtles` directory and only when absent: a custom `--output-dir` or
/// an existing `.gitignore` belongs to the user.
async fn write_output_dir(
  dir : String,
  root : String,
  results : Array[MutationResult],
  report : JsonReport,
  default_dir : Bool,
) -> Unit {
  @fs.mkdir(dir, recursive=true, allow_exist=true)
  if default_dir && !@fs.exists(path_join(dir, ".gitignore")) {
    @fs.write_file(path_join(dir, ".gitignore"), "*\n", create_mode=CreateNew)
  }
  ignore(
    sync_outputs(dir, "survivors", ".diff", results, result => {
      guard result.outcome is (Survived | Timeout) else { return None }
      let mutation = result.mutation
      let original = @fs.read_file(path_join(root, mutation.path)).text()
      let mutated = apply_mutation(original, mutation)
      Some(unified_mutation_diff(mutation.path, original, mutated))
    }),
  )
  write_json_report(path_join(dir, "report.json"), report)
}

///|
async fn write_json_report(path : String, report : JsonReport) -> Unit {
  let parent = @path.Path(path).dirname().to_string()
  if parent != "" {
    @fs.mkdir(parent, recursive=true, allow_exist=true)
  }
  let output = @json.to_json(report).stringify(indent=2) + "\n"
  @fs.write_file(path, output)
}
