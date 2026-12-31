///|
priv struct TestRuntime {
  journal : RunJournal?
  check_timeout_ms : Int32
  test_timeout_ms : Int32
  timeout_command : String?
  target : String?
}

///|
/// Share check/test classification between a standalone mutant and each
/// side of an amplified comparison. Check failures never count as kills.
async fn TestRuntime::classify(
  self : TestRuntime,
  root : String,
  packages : Array[String]?,
  mutant_id~ : String? = None,
  phase~ : String = "mutant",
) -> (Outcome, Array[String]?, Array[Kill]?) {
  match
    run_moon_command(
      root,
      ["check"],
      self.check_timeout_ms,
      self.timeout_command,
      target=self.target,
      journal=self.journal,
      phase=phase + "-check",
      mutant_id~,
    ) {
    CommandFailure => (Unviable, None, None)
    CommandTimeout => (Timeout, None, None)
    CommandSuccess => {
      let (outcome, kills) = self.run_tests(root, packages, mutant_id~, phase~)
      (outcome, packages, kills)
    }
  }
}

///|
async fn TestRuntime::run_tests(
  self : TestRuntime,
  root : String,
  packages : Array[String]?,
  extra_env~ : Map[String, String] = Map([]),
  mutant_id~ : String? = None,
  phase~ : String = "mutant",
) -> (Outcome, Array[Kill]?) {
  let started = @async.now()
  match
    run_moon_command(
      root,
      mutant_test_args(packages),
      self.test_timeout_ms,
      self.timeout_command,
      target=self.target,
      extra_env~,
      journal=self.journal,
      phase=phase + "-test",
      mutant_id~,
    ) {
    CommandSuccess => (Survived, None)
    CommandFailure => {
      let kills = last_test_failures(root)
      if kills is None && self.journal is Some(log) && !log.config.retain_logs {
        log.capture(
          root + "-moon-output.log",
          phase + "-unattributed",
          mutant_id,
          moon_executable,
          moon_args(mutant_test_args(packages), self.target),
          "failure",
          @async.now() - started,
          Some(self.test_timeout_ms),
        )
      }
      (Killed, kills)
    }
    CommandTimeout => (Timeout, None)
  }
}

///|
/// Execution receives only options that affect the oracle or survivor
/// analysis. Formatting, exit policy and CLI parsing stay outside the run.
priv struct RunOptions {
  timeout_ms : Int32
  timeout_multiplier : Double?
  jobs : Int32
  target : String?
  affected : Bool
  schemata : Bool
  property_dir : String?
  synthesize_tests : Bool
  pbt_witness : Bool
  pbt_amplify : Int32?
}

///|
priv struct RunResult {
  baseline_duration_ms : Int64
  baseline_check_ms : Int64
  baseline_test_ms : Int64
  results : Array[MutationResult]
  inactive : Array[Mutation]
  scope : String
  properties : Array[String]?
  synthesis : TestDrafts?
}

///|
/// The list and execution paths validate the same copy before planning.
async fn copy_reference(
  temp : String,
  root : String,
  snapshots : Map[String, Bytes]?,
) -> String {
  let reference = path_join(temp, "reference")
  @fs.mkdir(reference, recursive=true)
  copy_tree(root, root, reference)
  if snapshots is Some(files) {
    verify_diff_snapshots(reference, files)
    verify_diff_snapshots(root, files)
  }
  reference
}

///|
/// A missing dependency graph widens test scope. An unknown active-source
/// set for an explicit target must abort instead of fabricating survivors.
async fn resolve_run_plan(
  reference : String,
  options : RunOptions,
  journal~ : RunJournal? = None,
) -> MoonPlan? {
  let { target, affected, .. } = options
  guard affected || target is Some(_) else { return None }
  let plan = load_moon_plan(reference, target~, journal~) catch {
    error => {
      if target is Some(_) {
        fail("cannot read the target-aware plan: \{error}")
      }
      stderr_line(
        "warning: --affected disabled; cannot read test plan: \{error}",
      )
      return None
    }
  }
  if affected && plan.test_plan is None {
    stderr_line(
      "warning: --affected disabled; dry-run plan has unresolved module-local imports",
    )
  }
  Some(plan)
}

///|
async fn classify_batch(
  temp : String,
  reference : String,
  baseline : String,
  batch : MutationBatch,
  options : RunOptions,
  plan : TestPlan?,
  runtime : TestRuntime,
) -> Array[MutationResult] {
  let { jobs, schemata, .. } = options
  let { check_timeout_ms, test_timeout_ms, timeout_command, target, journal, } = runtime
  let classify = (workspace : String, mutation : Mutation) => {
    runtime.classify(
      workspace,
      plan.bind(p => p.test_packages_for(mutation)),
      mutant_id=Some(mutation_id(mutation)),
    )
  }
  let active_mutations = batch.mutations
  if schemata &&
    active_mutations.length() - batch.completed >= 2 &&
    active_mutations.any(m => {
      // Only groups with a matching SchemataCollectVisitor rule can pack.
      m.group
      is (Comparison
      | Boundary
      | Arithmetic
      | Boolean
      | Literal
      | Condition
      | Body
      | Algebraic)
    }) {
    let pruned = hover_prune_unviable(
      baseline,
      active_mutations,
      batch.slots,
      check_timeout_ms,
      timeout_command,
      target~,
      journal~,
    )
    if !pruned.is_empty() {
      progress(
        journal,
        "Hover: pruned \{pruned.length()} statically UNVIABLE mutant(s)",
      )
      for i in 0..<active_mutations.length() {
        if pruned.contains(i) {
          batch.record(i, verdict(active_mutations[i], Unviable))
        }
      }
    }
    let packed = prepare_schemata(
      temp,
      reference,
      active_mutations,
      batch.slots,
      check_timeout_ms,
      test_timeout_ms,
      timeout_command,
      target~,
      journal~,
    )
    if !packed.ready.is_empty() {
      let remaining = active_mutations.length() -
        batch.completed -
        packed.ready.length()
      progress(
        journal,
        "Schemata: \{packed.ready.length()} mutant(s) packed, \{remaining} fallback",
      )
      run_schemata_pool(temp, packed, batch, jobs, plan, runtime)
    }
    force_rmdir(packed.schemata_ref) catch {
      _ => ()
    }
  }
  run_mutation_pool(temp, reference, batch, jobs, classify)
}

///|
/// Amplification may change the outcome. Witnesses and suggestions only
/// see final survivors. Suggestions alone need no writable workspace.
async fn analyze_survivors(
  temp : String,
  reference : String,
  results : Array[MutationResult],
  options : RunOptions,
  runtime : TestRuntime,
) -> (Array[String]?, TestDrafts?) {
  let { property_dir, pbt_witness, pbt_amplify, .. } = options
  guard property_dir is Some(_) ||
    pbt_witness ||
    pbt_amplify is Some(_) ||
    options.synthesize_tests else {
    return (None, None)
  }
  let index = build_module_index(reference) catch {
    err => {
      if options.synthesize_tests {
        raise err
      }
      stderr_line(
        "warning: survivor analysis skipped; could not index the module",
      )
      return (None, None)
    }
  }
  let { test_timeout_ms, timeout_command, target, .. } = runtime
  if pbt_witness || pbt_amplify is Some(_) {
    let analysis = path_join(temp, "analysis")
    @fs.mkdir(analysis, recursive=true)
    copy_tree(reference, reference, analysis)
    if pbt_amplify is Some(factor) {
      run_pbt_amplify(analysis, reference, results, index, factor, runtime)
    }
    if pbt_witness {
      run_pbt_witness(
        analysis,
        reference,
        results,
        index,
        test_timeout_ms,
        timeout_command,
        target~,
        journal=runtime.journal,
      )
    }
  }
  let drafts = if options.synthesize_tests {
    enter_stage(runtime.journal, "test-synthesis")
    Some(synthesize_tests(temp, reference, results, index, runtime))
  } else {
    None
  }
  guard property_dir is Some(output_dir) else { return (None, drafts) }
  (
    Some(
      emit_property_files(
        output_dir,
        results,
        index,
        module_name_of(reference),
        target,
      ),
    ),
    drafts,
  )
}

///|
/// The baseline and all workers start from a single pristine reference.
/// The outer directory is disposable even on cancellation.
async fn run_mutations(
  root : String,
  mutations : Array[Mutation],
  reuse : Array[MutationResult?],
  options : RunOptions,
  diff_snapshots~ : Map[String, Bytes]? = None,
  expected_files~ : Map[String, String]? = None,
  journal~ : RunJournal? = None,
) -> RunResult {
  let { timeout_ms, timeout_multiplier, target, affected, .. } = options
  let temp = @fs.tmpdir(prefix="mootant")
  defer @async.protect_from_cancel(() => force_rmdir(temp) catch { _ => () })
  let reference = copy_reference(temp, @fs.realpath(root), diff_snapshots)
  if expected_files is Some(files) &&
    !fingerprints_match(files, fingerprint_files(reference)) {
    fail("module inputs changed while creating the reference workspace")
  }
  if target is Some(_) || affected {
    enter_stage(journal, "plan")
  }
  let moon_plan = resolve_run_plan(reference, options, journal~)
  let plan = if affected { moon_plan.bind(p => p.test_plan) } else { None }
  let (active, cached, inactive) = match (target, moon_plan) {
    (Some(selected), Some(p)) => {
      let (active, cached, inactive) = partition_by_active_source(
        mutations,
        reuse,
        p.active_sources,
      )
      progress(
        journal,
        "Target: \{selected} — \{active.length()} active, \{inactive.length()} target-inactive mutation(s)",
      )
      for file in unique_sorted_paths(inactive) {
        progress(journal, "  target-inactive: \{file}")
      }
      (active, cached, inactive)
    }
    _ => (mutations, reuse, [])
  }
  if journal is Some(log) &&
    !inactive.is_empty() &&
    (log.config.rerun_survivors || !log.config.only.is_empty()) {
    log.reason = Some("target_inactive")
    log.unverified = inactive.map(mutation_id)
    fail(
      "unverified ID(s) inactive for this target: " + log.unverified.join(", "),
    )
  }
  let baseline = path_join(temp, "baseline")
  @fs.mkdir(baseline, recursive=true)
  copy_tree(reference, reference, baseline)
  progress(journal, "Baseline: moon check + moon test on pristine copy ...")
  let started = @async.now()
  let timeout_command = probe_group_timeout(temp)
  let (baseline_check_ms, baseline_test_ms) = validate_workspace(
    baseline,
    reference,
    timeout_ms * 10,
    timeout_command,
    target~,
    journal~,
  )
  let baseline_duration_ms = @async.now() - started
  progress(journal, "Baseline: ok")
  let (check_timeout_ms, test_timeout_ms) = effective_timeouts(
    timeout_ms, timeout_multiplier, baseline_check_ms, baseline_test_ms,
  )
  match timeout_multiplier {
    Some(_) =>
      progress(
        journal,
        "Timeouts: check \{check_timeout_ms / 1000}s, test \{test_timeout_ms / 1000}s (from baseline)",
      )
    None => ()
  }

  enter_stage(journal, "classification")
  let runtime = TestRuntime::{
    journal,
    check_timeout_ms,
    test_timeout_ms,
    timeout_command,
    target,
  }
  let quiet = match journal {
    Some(log) => log.config.agent || log.config.format != Text
    None => false
  }
  if journal is Some(log) {
    log.selected = active.length()
  }
  let batch = MutationBatch::new(active, cached, quiet~, journal~)
  let results = classify_batch(
    temp, reference, baseline, batch, options, plan, runtime,
  )
  enter_stage(journal, "analysis")
  let (properties, synthesis) = analyze_survivors(
    temp, reference, results, options, runtime,
  )
  {
    baseline_duration_ms,
    baseline_check_ms,
    baseline_test_ms,
    results,
    inactive,
    scope: if plan is Some(_) {
      "affected"
    } else {
      "module"
    },
    properties,
    synthesis,
  }
}
