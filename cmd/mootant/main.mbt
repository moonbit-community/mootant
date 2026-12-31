///|
/// `moon --version`, best-effort — the report records it so --iterate can
/// refuse to reuse verdicts produced by a different toolchain.
async fn capture_moon_version() -> String? {
  let tmp = @fs.tmpdir(prefix="mootant-version")
  defer @async.protect_from_cancel(() => force_rmdir(tmp) catch { _ => () })
  let log = path_join(tmp, "moon-version.log")
  let output = @process.redirect_to_file(log)
  let code = @process.run("moon", ["--version"], stdout=output, stderr=output) catch {
    _ => return None
  }
  guard code == 0 else { return None }
  let text = @fs.read_file(log).text() catch { _ => return None }
  let lines = text.split("\n").collect()
  if lines.length() == 0 {
    return None
  }
  let trimmed = lines[0].trim().to_owned()
  if trimmed == "" {
    None
  } else {
    Some(trimmed)
  }
}

///|
/// Content fingerprints of every file classification can observe: all .mbt
/// sources (tests included — a test change can flip an outcome), package and
/// module manifests, and mootant.toml. --iterate refuses reuse the moment
/// any of these diverge from the recorded run.
async fn fingerprint_files(root : String) -> Map[String, String] {
  let files : Array[String] = []
  collect_module_files(
    root,
    root,
    path => is_fingerprint_file(@path.Path(path).basename().to_owned()),
    files,
  )
  let fingerprints : Map[String, String] = Map([])
  for relative in files {
    let bytes = @fs.read_file(path_join(root, relative)).binary() catch {
      error => fail("cannot fingerprint \{relative}: \{error}")
    }
    fingerprints[relative] = fingerprint_hex(fnv1a(bytes))
  }
  fingerprints
}

///|
/// The callback lets tests deterministically model an edit during planning.
async fn plan_mutation_list(
  root : String,
  mutations : Array[Mutation],
  target : String?,
  after_plan : async () -> Unit,
  diff_snapshots~ : Map[String, Bytes]? = None,
) -> (Array[Mutation], Array[Mutation]) {
  match diff_snapshots {
    Some(snapshots) => verify_diff_snapshots(root, snapshots)
    None => ()
  }
  let has_snapshots = match diff_snapshots {
    Some(snapshots) => !snapshots.is_empty()
    None => false
  }
  let (listed, inactive) = if target is None && !has_snapshots {
    (mutations, [])
  } else {
    let temp = @fs.tmpdir(prefix="mootant-list")
    defer @async.protect_from_cancel(() => force_rmdir(temp) catch { _ => () })
    let reference = copy_reference(temp, root, diff_snapshots)
    match target {
      Some(_) => {
        let plan = load_moon_plan(reference, target~)
        let (active, _, inactive) = partition_by_active_source(
          mutations,
          [],
          plan.active_sources,
        )
        (active, inactive)
      }
      None => (mutations, [])
    }
  }
  after_plan()
  match diff_snapshots {
    Some(snapshots) => verify_diff_snapshots(root, snapshots)
    None => ()
  }
  (listed, inactive)
}

///|
async fn run_cli(root : String, log : RunJournal) -> Int32 {
  let request = requested_recheck(root, log)
  let config = match request {
    Some(r) => { ..log.config, target: r.target, }
    None => log.config
  }
  let project = load_project_config(root)
  let operators = match config.operators {
    Some(groups) => Some(groups)
    None =>
      match request {
        Some(r) => Some(r.groups)
        None => project.operators
      }
  }
  let project_config = { ..project, operators, }
  let options_json = selection_options(config, project_config)
  let output_dir = log.dir
  let default_dir = config.output_dir is None
  let targeted = request is Some(_)
  let journal = Some(log)
  log.stage = "discovery"
  let diff : (DiffInputs, JsonDiffSelection)? = match config.in_diff {
    Some(path) => {
      let raw = read_diff_limited(path, 64 * 1024 * 1024)
      let sections = parse_diff_sections(raw) catch {
        error => fail("diff \{path}: \{error}")
      }
      let inputs = prepare_diff_inputs(root, path, sections) catch {
        error => fail("diff \{path}: \{error}")
      }
      Some(
        (
          inputs,
          {
            fingerprint_algorithm: "fnv1a64-v1",
            fingerprint: fingerprint_hex(fnv1a(raw)),
            validation: "represented-new-side-v1",
          },
        ),
      )
    }
    None => None
  }
  let snapshots = match diff {
    Some((inputs, _)) => Some(inputs.snapshots)
    None => None
  }
  let skipped : Array[SkippedFile] = []
  let skipped_blocks : Array[SkippedBlock] = []
  let discovered_mutations = discover_mutations(
    root,
    None,
    project_config,
    skipped,
    skipped_blocks,
    snapshot_sources=snapshots,
    file_filters=config.file_filters,
  )
  let (mutations, diff_excluded, diff_metadata) = match diff {
    Some((inputs, metadata)) => {
      let selection = select_diff_mutations(inputs, discovered_mutations)
      (selection.mutations, selection.excluded, Some(metadata))
    }
    None =>
      match request {
        Some(r) => (select_recheck(discovered_mutations, r, log), 0, None)
        None => (discovered_mutations, 0, None)
      }
  }
  match snapshots {
    Some(snapshot) => verify_diff_snapshots(root, snapshot)
    None => ()
  }
  if diff_metadata is Some(_) {
    progress(
      journal,
      "Diff selection: \{mutations.length()} selected, \{diff_excluded} excluded before target filtering (represented new side only).",
    )
    if mutations.is_empty() {
      progress(
        journal, "No mutants selected; use a full run without --in-diff to assess changes outside added source lines, including test-only changes.",
      )
    }
  }
  if mutations.is_empty() {
    progress(journal, "No mutations found.")
  } else {
    progress(journal, "Found \{mutations.length()} mutation(s).")
  }
  if skipped.length() > 0 {
    progress(
      journal,
      "Skipped \{skipped.length()} file(s) that failed to parse:",
    )
    for entry in skipped {
      progress(journal, "  \{entry.path}: \{entry.error}")
    }
  }
  if skipped_blocks.length() > 0 {
    progress(
      journal,
      "Skipped \{skipped_blocks.length()} block(s) marked with a mootant skip marker.",
    )
  }
  if config.list {
    log.stage = "plan"
    let (listed, inactive) = plan_mutation_list(
      root,
      mutations,
      config.target,
      () => (),
      diff_snapshots=snapshots,
    )
    if targeted && !inactive.is_empty() {
      log.unverified = inactive.map(mutation_id)
      log.reason = Some("target_inactive")
      fail(
        "UNVERIFIED: inactive IDs for this target: " + log.unverified.join(", "),
      )
    }
    let selection = selection_info(
      discovered_mutations.length(),
      diff_excluded,
      diff_metadata,
      targeted,
      listed.length(),
      inactive.length(),
      0,
    )
    emit_list(
      root, config, log, listed, inactive, skipped_blocks, skipped, selection, options_json,
    )
    return 0
  }
  let moon_version = capture_moon_version()
  let files = fingerprint_files(root)
  let mutation_engine = configured_mutation_engine(config.schemata)
  let reuse = if config.iterate && !config.affected && !targeted {
    iterate_reuse(
      output_dir,
      mutations,
      files,
      moon_version,
      config.target,
      mutation_engine,
      journal~,
    )
  } else {
    if config.iterate && targeted {
      progress(journal, "Iterate: targeted rechecks always run fresh")
    } else if config.iterate && config.affected {
      progress(
        journal, "Iterate: --affected runs fresh because test scope may differ",
      )
    }
    Array::make(mutations.length(), None)
  }
  let options : RunOptions = {
    timeout_ms: config.timeout_ms,
    timeout_multiplier: config.timeout_multiplier,
    jobs: config.jobs,
    affected: config.affected,
    target: config.target,
    schemata: config.schemata,
    property_dir: if config.emit_properties {
      Some(output_dir)
    } else {
      None
    },
    pbt_witness: config.pbt_witness,
    synthesize_tests: config.synthesize_tests,
    pbt_amplify: config.pbt_amplify,
  }
  let run = run_mutations(
    root,
    mutations,
    reuse,
    options,
    diff_snapshots=snapshots,
    journal~,
    expected_files=if snapshots is Some(_) ||
      config.iterate ||
      targeted ||
      config.agent ||
      config.synthesize_tests {
      Some(files)
    } else {
      None
    },
  )
  enter_stage(journal, "publication")
  if (targeted || config.agent || config.synthesize_tests) &&
    !fingerprints_match(files, fingerprint_files(root)) {
    log.unverified = run.results.map(r => mutation_id(r.mutation))
    log.reason = Some("inputs_changed")
    fail(
      "module inputs changed during the run. Recheck against the current source and tests",
    )
  }
  let results = run.results
  let regressions = if config.emit_regressions {
    write_regression_templates(output_dir, results)
  } else {
    []
  }
  let run_id = log.id
  let report = build_report(
    root,
    moon_version,
    run,
    skipped,
    files,
    regressions~,
    target=config.target,
    run_id~,
    discovered=Some(discovered_mutations.length()),
    diff_excluded~,
    diff_metadata~,
    mutation_engine~,
    targeted~,
  )
  let { survived, timeout, score, .. } = report.summary
  let strict = (config.agent || targeted) &&
    report.verification is ("empty" | "no_viable" | "incomplete")
  let unresolved = targeted && results.any(r => r.outcome != Killed)
  let code = if strict || unresolved {
    1
  } else {
    final_exit_code(survived, timeout, score, config.fail_under)
  }
  if targeted {
    log.unverified = results
      .filter(r => r.outcome is (Unviable | Timeout))
      .map(r => mutation_id(r.mutation))
  }
  let report = {
    ..report,
    verification: if targeted && !log.unverified.is_empty() {
      "unverified"
    } else {
      report.verification
    },
    options: Some(options_json),
    quality_exit_code: Some(code),
    recheck: request.map(r => recheck_status(r, results, files)),
    test_synthesis: match run.synthesis {
      Some(drafts) => Some(publish_test_patches(output_dir, results, drafts))
      None => None
    },
    diagnostics: log.diagnostics(),
  }
  log.quality = Some(code)
  enrich_findings(report, results, config, log)
  write_output_dir(output_dir, root, results, report, default_dir)
  log.published = true
  let report_path = path_join(output_dir, "report.json")
  if config.json_report is Some(path) {
    log.stage = "export"
    if !is_canonical_export(path, output_dir) {
      write_json_report(path, report)
    }
  }
  log.reason = Some(report.verification)
  log.stage = "completed"
  log.save("completed", Some(code), None)
  emit_report(report, report_path, config)
  if config.format == Text && !config.agent {
    let attention = needs_attention(results)
    if !attention.is_empty() {
      println("")
      println("Mutants needing attention:")
      for result in attention {
        println(
          "  \{describe_result(result)} [\{mutation_id(result.mutation)}]",
        )
      }
    }
  }
  code
}

///|
/// The mutants a user must act on, in report order.
fn needs_attention(results : Array[MutationResult]) -> Array[MutationResult] {
  results.filter(result => {
    result.outcome == Survived || result.outcome == Timeout
  })
}

///|
/// One recap line: outcome, location and edit, and the operator group.
fn describe_result(result : MutationResult) -> String {
  "\{outcome_name(result.outcome)} \{describe_mutation(result.mutation)} [\{operator_group_name(result.mutation.group)}]"
}

///|
/// A `--fail-under` threshold replaces the default all-or-nothing verdict:
/// met → 0 even with surviving mutants, missed → 1. TIMEOUT mutants already
/// count as not-killed in the score, so timing-out code cannot hide behind a
/// threshold. Setup failures exit 2 regardless (handled by `main`).
fn final_exit_code(
  survived : Int32,
  timeout : Int32,
  score : Double,
  fail_under : Double?,
) -> Int32 {
  match fail_under {
    Some(threshold) => if score >= threshold { 0 } else { 1 }
    None => if survived > 0 || timeout > 0 { 1 } else { 0 }
  }
}

///|
fn describe_mutation(mutation : Mutation) -> String {
  let replacement = if mutation.replacement.is_empty() {
    "<delete>"
  } else {
    mutation.replacement
  }
  "\{mutation.path}:\{mutation.line}:\{mutation.column}: \{mutation.original} -> \{replacement}"
}

///|
/// Rendering consumes the same final report that is written to disk.
fn summary_lines(report : JsonReport, threshold : Double?) -> Array[String] {
  let s = report.summary
  let lines = ["", "Mutation testing complete:"]
  if report.target is String(target) {
    lines.push("  target:    \{target}")
  }
  lines.append([
    "  killed:    \{s.killed}",
    "  survived:  \{s.survived}",
    "  timeout:   \{s.timeout}",
    "  unviable:  \{s.unviable}",
  ])
  if report.inactive_mutants > 0 {
    lines.push("  inactive:  \{report.inactive_mutants} (excluded from score)")
  }
  if s.reused > 0 {
    lines.push("  reused:    \{s.reused}")
  }
  lines.push("  score:     \{s.score}%")
  if report.selection.scope != "configured" {
    lines.push(
      "  scope:     score applies only to selected mutants, not the full module",
    )
  }
  if report.mutants.is_empty() {
    lines.push("  empty:     100% is the empty-set score. No mutants verified.")
  } else if s.killed + s.survived + s.timeout == 0 {
    lines.push("  empty:     no viable mutants verified")
  }
  for
    (label, split) in [
      ("public:    ", s.score_public),
      ("private:   ", s.score_private),
    ] {
    if split.mutants > 0 {
      let viable = split.mutants - split.unviable
      lines.push(
        "  \{label}\{split.score}% (\{split.killed}/\{viable} viable killed, \{split.mutants} mutants)",
      )
    }
  }
  let tests = report.mutants.length() -
    s.score_public.mutants -
    s.score_private.mutants
  if tests > 0 {
    lines.push(
      "  test:      \{tests} mutant(s) in test blocks (outside the score split)",
    )
  }
  if threshold is Some(value) {
    let status = if s.score >= value { "met" } else { "NOT met" }
    lines.push("  threshold: >=\{value}% \{status}")
  }
  lines
}
