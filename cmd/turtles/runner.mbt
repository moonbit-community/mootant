///|
async fn classify_mutant(
  root : String,
  mutation : Mutation,
  check_timeout_ms : Int32,
  test_timeout_ms : Int32,
  plan : TestPlan?,
  timeout_command : String?,
  target~ : String? = None,
) -> (Outcome, Array[String]?, Array[Kill]?) {
  match
    run_moon_command(
      root,
      ["check"],
      check_timeout_ms,
      timeout_command,
      target~,
    ) {
    CommandFailure => return (Unviable, None, None)
    CommandTimeout => return (Timeout, None, None)
    CommandSuccess => ()
  }
  let packages = plan.bind(p => p.test_packages_for(mutation))
  let (outcome, kills) = classify_tests(
    root,
    packages,
    test_timeout_ms,
    timeout_command,
    target~,
  )
  (outcome, packages, kills)
}

///|
async fn classify_tests(
  root : String,
  packages : Array[String]?,
  timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  extra_env~ : Map[String, String] = Map([]),
) -> (Outcome, Array[Kill]?) {
  match
    run_moon_command(
      root,
      mutant_test_args(packages),
      timeout_ms,
      timeout_command,
      target~,
      extra_env~,
    ) {
    CommandSuccess => (Survived, None)
    CommandFailure => (Killed, last_test_failures(root))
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
) -> MoonPlan? {
  let { target, affected, .. } = options
  guard affected || target is Some(_) else { return None }
  let plan = load_moon_plan(reference, target~) catch {
    error => {
      if target is Some(_) {
        fail("cannot read the target-aware plan: \{error}")
      }
      println("warning: --affected disabled; cannot read test plan: \{error}")
      return None
    }
  }
  if affected && plan.test_plan is None {
    println(
      "warning: --affected disabled; dry-run plan has unresolved module-local imports",
    )
  }
  Some(plan)
}

///|
priv struct TestRuntime {
  check_timeout_ms : Int32
  test_timeout_ms : Int32
  timeout_command : String?
  target : String?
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
  let { check_timeout_ms, test_timeout_ms, timeout_command, target, } = runtime
  let classify = (workspace : String, mutation : Mutation) => {
    classify_mutant(
      workspace,
      mutation,
      check_timeout_ms,
      test_timeout_ms,
      plan,
      timeout_command,
      target~,
    )
  }
  let active_mutations = batch.mutations
  if schemata && active_mutations.length() - batch.completed >= 2 {
    let pruned = hover_prune_unviable(
      baseline,
      active_mutations,
      batch.slots,
      check_timeout_ms,
      timeout_command,
      target~,
    )
    if !pruned.is_empty() {
      println("Hover: pruned \{pruned.length()} statically UNVIABLE mutant(s)")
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
    )
    if !packed.ready.is_empty() {
      let remaining = active_mutations.length() -
        batch.completed -
        packed.ready.length()
      println(
        "Schemata: \{packed.ready.length()} mutant(s) packed, \{remaining} fallback",
      )
      run_schemata_pool(
        temp,
        packed,
        batch,
        jobs,
        test_timeout_ms,
        plan,
        timeout_command,
        target~,
      )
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
) -> Array[String]? {
  let { property_dir, pbt_witness, pbt_amplify, .. } = options
  guard property_dir is Some(_) || pbt_witness || pbt_amplify is Some(_) else {
    return None
  }
  let index = build_module_index(reference) catch {
    _ => {
      println("warning: survivor analysis skipped; could not index the module")
      return None
    }
  }
  let { check_timeout_ms, test_timeout_ms, timeout_command, target, } = runtime
  if pbt_witness || pbt_amplify is Some(_) {
    let analysis = path_join(temp, "analysis")
    @fs.mkdir(analysis, recursive=true)
    copy_tree(reference, reference, analysis)
    if pbt_amplify is Some(factor) {
      run_pbt_amplify(
        analysis,
        reference,
        results,
        index,
        factor,
        check_timeout_ms,
        test_timeout_ms,
        timeout_command,
        target~,
      )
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
      )
    }
  }
  guard property_dir is Some(output_dir) else { return None }
  Some(
    emit_property_files(
      output_dir,
      results,
      index,
      module_name_of(reference),
      target,
    ),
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
) -> RunResult {
  let { timeout_ms, timeout_multiplier, target, affected, .. } = options
  let temp = @fs.tmpdir(prefix="turtles")
  defer @async.protect_from_cancel(() => force_rmdir(temp) catch { _ => () })
  let reference = copy_reference(temp, @fs.realpath(root), diff_snapshots)
  if expected_files is Some(files) &&
    !fingerprints_match(files, fingerprint_files(reference)) {
    fail("module inputs changed while creating the reference workspace")
  }
  let moon_plan = resolve_run_plan(reference, options)
  let plan = if affected { moon_plan.bind(p => p.test_plan) } else { None }
  let (active, cached, inactive) = match (target, moon_plan) {
    (Some(selected), Some(p)) => {
      let (active, cached, inactive) = partition_by_active_source(
        mutations,
        reuse,
        p.active_sources,
      )
      println(
        "Target: \{selected} — \{active.length()} active, \{inactive.length()} target-inactive mutation(s)",
      )
      for file in unique_sorted_paths(inactive) {
        println("  target-inactive: \{file}")
      }
      (active, cached, inactive)
    }
    _ => (mutations, reuse, [])
  }
  let baseline = path_join(temp, "baseline")
  @fs.mkdir(baseline, recursive=true)
  copy_tree(reference, reference, baseline)
  println("Baseline: moon check + moon test on pristine copy ...")
  let started = @async.now()
  let timeout_command = probe_group_timeout(temp)
  let (baseline_check_ms, baseline_test_ms) = validate_workspace(
    baseline,
    reference,
    timeout_ms * 10,
    timeout_command,
    target~,
  )
  let baseline_duration_ms = @async.now() - started
  println("Baseline: ok")
  let (check_timeout_ms, test_timeout_ms) = effective_timeouts(
    timeout_ms, timeout_multiplier, baseline_check_ms, baseline_test_ms,
  )
  match timeout_multiplier {
    Some(_) =>
      println(
        "Timeouts: check \{check_timeout_ms / 1000}s, test \{test_timeout_ms / 1000}s (from baseline)",
      )
    None => ()
  }

  let runtime = TestRuntime::{
    check_timeout_ms,
    test_timeout_ms,
    timeout_command,
    target,
  }
  let batch = MutationBatch::new(active, cached)
  let results = classify_batch(
    temp, reference, baseline, batch, options, plan, runtime,
  )
  let properties = analyze_survivors(temp, reference, results, options, runtime)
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
  }
}
