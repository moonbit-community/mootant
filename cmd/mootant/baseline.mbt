///|
/// Run an unchanged copy before classifying mutants: divergence between the
/// original module and its temporary workspace is a setup error, not mutant
/// evidence. The baseline gets a generous budget (10x the per-mutant
/// timeout): a slow-but-valid first build must not abort the run, while a
/// mutant that hangs is still bounded by `timeout_ms`.
async fn validate_workspace(
  workspace : String,
  reference : String,
  timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  journal~ : RunJournal? = None,
) -> (Int64, Int64) {
  enter_stage(journal, "baseline-check")
  let check_started = @async.now()
  match
    run_moon_command(
      workspace,
      ["check"],
      timeout_ms,
      timeout_command,
      target~,
      journal~,
      phase="baseline-check",
    ) {
    CommandSuccess => ()
    CommandFailure =>
      fail(
        "temporary workspace failed `moon check`; refusing to classify mutants",
      )
    CommandTimeout =>
      fail("temporary workspace validation timed out during `moon check`")
  }
  let check_ms = @async.now() - check_started
  let test_ms = baseline_test_run(
    workspace,
    reference,
    timeout_ms,
    timeout_command,
    target~,
    journal~,
  )
  (check_ms, test_ms)
}

///|
/// Determinism guard: the baseline test suite runs twice with the
/// structured oracle, sweeping the workspace back to its pristine
/// snapshot in between — the same state every mutant workspace starts
/// from. Divergence therefore reports genuine nondeterminism (a
/// property seeded from time, or any other flaky test that can flip
/// KILLED/SURVIVED at random), not state the first run left behind;
/// it aborts naming the unstable tests.
async fn baseline_test_run(
  workspace : String,
  reference : String,
  timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  journal~ : RunJournal? = None,
) -> Int64 {
  enter_stage(journal, "baseline-test")
  let test_args = mutant_test_args(None)
  let baseline = Workspace::capture(workspace, reference)
  let first_started = @async.now()
  let first = run_moon_command(
    workspace,
    test_args,
    timeout_ms,
    timeout_command,
    target~,
    journal~,
    phase="baseline-test",
  )
  let first_ms = @async.now() - first_started
  match first {
    CommandTimeout =>
      fail("temporary workspace validation timed out during `moon test`")
    _ => ()
  }
  let first_kills = last_test_failures(workspace)
  baseline.reset()
  let second_started = @async.now()
  let second = run_moon_command(
    workspace,
    test_args,
    timeout_ms,
    timeout_command,
    target~,
    journal~,
    phase="baseline-test",
  )
  let second_ms = @async.now() - second_started
  match second {
    CommandTimeout =>
      fail("temporary workspace validation timed out during `moon test`")
    _ => ()
  }
  let second_kills = last_test_failures(workspace)
  let first_failed = first == CommandFailure
  let second_failed = second == CommandFailure
  if first_failed != second_failed {
    abort_unstable_baseline(first_kills, second_kills)
  }
  if first_failed {
    match (first_kills, second_kills) {
      (Some(first_set), Some(second_set)) => {
        let unstable = unstable_kills(first_set, second_set)
        if unstable.length() > 0 {
          abort_unstable_baseline(first_kills, second_kills)
        }
      }
      _ => ()
    }
    let failures = first_kills
      .unwrap_or([])
      .iter()
      .take(3)
      .map(describe_kill)
      .collect()
    let detail = if failures.is_empty() {
      ""
    } else {
      ": " + failures.join(", ")
    }
    fail(
      "temporary workspace failed `moon test`; refusing to classify mutants\{detail}",
    )
  }
  if first_ms > second_ms {
    first_ms
  } else {
    second_ms
  }
}

///|
/// Abort the run when the two baseline executions disagree. When the
/// oracle produced failure records the unstable tests are named;
/// without them only the divergence itself can be reported.
fn abort_unstable_baseline(
  first_kills : Array[Kill]?,
  second_kills : Array[Kill]?,
) -> Unit raise {
  // A passing run reports no records at all, so treat a missing stream
  // as an empty failure set — its counterpart still names the tests.
  let first_set = match first_kills {
    Some(kills) => kills
    None => []
  }
  let second_set = match second_kills {
    Some(kills) => kills
    None => []
  }
  let unstable = unstable_kills(first_set, second_set)
  let names = if unstable.is_empty() {
    ""
  } else {
    "; unstable test(s): \{unstable.map(describe_kill).join(", ")}"
  }
  fail(
    "baseline `moon test` outcomes differ between two runs\{names}; fix or reseed flaky tests (e.g. pass an explicit `seed~` to `quickcheck.check`) before mutation testing",
  )
}

///|
/// Per-phase mutant timeouts. With `--timeout-multiplier`, each phase is
/// bounded by N times its measured baseline duration, floored at 10s so a
/// sub-second baseline cannot starve a legitimately slower mutant build.
/// The check bound is scaled off `max(check, test)`, not `check` alone:
/// the baseline check runs on a warm copy, while a mutant's check must
/// recompile the mutated package plus everything that links it — on a
/// hub package that recompile can exceed the entire warm test baseline
/// (observed: moonbitlang/core `internal/strconv` checks >10s).
fn effective_timeouts(
  timeout_ms : Int32,
  timeout_multiplier : Double?,
  baseline_check_ms : Int64,
  baseline_test_ms : Int64,
) -> (Int32, Int32) {
  match timeout_multiplier {
    None => (timeout_ms, timeout_ms)
    Some(multiplier) => {
      let floor = 10000
      let check_base = if baseline_check_ms > baseline_test_ms {
        baseline_check_ms
      } else {
        baseline_test_ms
      }
      let check_ms = (multiplier * check_base.to_double()).to_int()
      let test_ms = (multiplier * baseline_test_ms.to_double()).to_int()
      (
        if check_ms > floor {
          check_ms
        } else {
          floor
        },
        if test_ms > floor {
          test_ms
        } else {
          floor
        },
      )
    }
  }
}
