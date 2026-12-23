///|
/// One slot per active mutation for the entire run. Reuse, static pruning
/// and either execution strategy all publish through the same operation.
/// Abstaining leaves a slot open for the standalone pass.
priv struct MutationBatch {
  mutations : Array[Mutation]
  slots : Array[MutationResult?]
  journal : RunJournal?
  quiet : Bool
  mut completed : Int32
}

///|
fn MutationBatch::new(
  mutations : Array[Mutation],
  reuse : Array[MutationResult?],
  quiet~ : Bool = false,
  journal~ : RunJournal? = None,
) -> MutationBatch raise {
  guard mutations.length() == reuse.length() else {
    fail("misaligned reuse results")
  }
  let batch : MutationBatch = {
    mutations,
    slots: Array::make(mutations.length(), None),
    completed: 0,
    quiet,
    journal,
  }
  for i, prior in reuse {
    if prior is Some(result) {
      batch.record(i, result)
    }
  }
  batch
}

///|
fn MutationBatch::record(
  self : MutationBatch,
  index : Int32,
  result : MutationResult,
) -> Unit raise {
  guard self.slots[index] is None && self.mutations[index] == result.mutation else {
    fail("duplicate or misaligned mutation result at index \{index}")
  }
  self.slots[index] = Some(result)
  self.completed += 1
  if self.journal is Some(log) {
    log.processed = self.completed
  }
  if self.quiet {
    return
  }
  let label = if result.reused {
    "REUSED"
  } else {
    outcome_name(result.outcome)
  }
  let kills = if result.reused { "" } else { describe_kills(result) }
  println(
    "[\{self.completed}/\{self.slots.length()}] \{label} \{describe_mutation(result.mutation)}\{kills}",
  )
}

///|
fn MutationBatch::pending(self : MutationBatch) -> Array[Int32] {
  let indices = []
  for i, slot in self.slots {
    if slot is None {
      indices.push(i)
    }
  }
  indices
}

///|
fn MutationBatch::finish(self : MutationBatch) -> Array[MutationResult] raise {
  self.slots.mapi((i, slot) => {
    guard slot is Some(result) else { fail("missing verdict at index \{i}") }
    result
  })
}

///|
fn verdict(
  mutation : Mutation,
  outcome : Outcome,
  duration_ms~ : Int64 = 0L,
  packages~ : Array[String]? = None,
  kills~ : Array[Kill]? = None,
  reused~ : Bool = false,
) -> MutationResult {
  {
    mutation,
    outcome,
    duration_ms,
    reused,
    packages,
    kills,
    witness: None,
    witness_skipped: None,
    amplified: None,
  }
}

///|
/// Each worker claims a task synchronously before the next suspension.
/// A prebuilt directory stays alive until all users of its binaries finish.
async fn[T] run_workers(
  temp : String,
  reference : String,
  jobs : Int32,
  tasks : Array[T],
  perform : async (Workspace, T) -> Unit,
  warm_worker~ : String? = None,
  shared_build~ : Bool = false,
) -> Unit {
  guard tasks.is_empty() || jobs > 0 else {
    fail("expected positive worker count")
  }
  let next = Ref(0)
  let count = if jobs < tasks.length() { jobs } else { tasks.length() }
  @async.with_task_group(group => {
    if warm_worker is Some(dir) {
      group.add_defer(() => {
        @async.protect_from_cancel(() => force_rmdir(dir) catch { _ => () })
      })
    }
    for w in 0..<count {
      group.spawn_bg(() => {
        let warm = w == 0 && warm_worker is Some(_)
        let root = if warm {
          warm_worker.unwrap()
        } else {
          let prefix = if warm_worker is Some(_) {
            "schemata-worker"
          } else {
            "worker"
          }
          let root = path_join(temp, "\{prefix}-\{w}")
          @fs.mkdir(root, recursive=true)
          copy_tree(reference, reference, root)
          root
        }
        defer @async.protect_from_cancel(() => {
          if !warm {
            force_rmdir(root) catch {
              _ => ()
            }
          }
        })
        let worker = Workspace::capture(
          root,
          reference,
          shared_build=warm && shared_build,
        )
        while next.val < tasks.length() {
          let task = tasks[next.val]
          next.val += 1
          perform(worker, task)
          worker.reset()
        }
      })
    }
  })
}

///|
/// This final pass covers every remaining slot, including incompatible
/// schemata edits and unattributed crashes. No index remapping is needed.
async fn run_mutation_pool(
  temp : String,
  reference : String,
  batch : MutationBatch,
  jobs : Int32,
  classify : async (String, Mutation) -> (Outcome, Array[String]?, Array[Kill]?),
) -> Array[MutationResult] {
  run_workers(temp, reference, jobs, batch.pending(), (worker, i) => {
    let mutation = batch.mutations[i]
    worker.apply(mutation)
    let started = @async.now()
    let (outcome, packages, kills) = classify(worker.root, mutation)
    batch.record(
      i,
      verdict(
        mutation,
        outcome,
        duration_ms=@async.now() - started,
        packages~,
        kills~,
      ),
    )
  })
  batch.finish()
}

///|
/// Direct execution is sequential. Recheck its timeouts under Moon's own
/// scheduler. An unattributed crash can be an instrumentation artifact, so
/// leave the slot open for confirmation by the single-mutant pass.
async fn run_schemata_pool(
  temp : String,
  schemata : SchemataPlan,
  batch : MutationBatch,
  jobs : Int32,
  plan : TestPlan?,
  runtime : TestRuntime,
) -> Unit {
  run_workers(
    temp,
    schemata.schemata_ref,
    jobs,
    schemata.ready,
    (worker, entry) => {
      let packages = plan.bind(p => p.test_packages_for(entry.mutation))
      let extra_env = Map([(schemata_env_var, entry.mutant_id.to_string())])
      let started = @async.now()
      let direct = match schemata.direct_plan {
        Some(dp) =>
          Some(
            run_direct_test_plan(
              worker.root,
              dp,
              packages,
              runtime.test_timeout_ms,
              runtime.timeout_command,
              extra_env~,
              journal=runtime.journal,
              mutant_id=Some(mutation_id(entry.mutation)),
            ),
          )
        None => None
      }
      let (outcome, kills) = match direct {
        Some((outcome, kills, _)) if outcome != Timeout => (outcome, kills)
        _ => {
          if direct is Some(_) {
            worker.reset()
          }
          runtime.run_tests(
            worker.root,
            packages,
            extra_env~,
            mutant_id=Some(mutation_id(entry.mutation)),
          )
        }
      }
      if outcome == Killed && kills.unwrap_or([]).is_empty() {
        return
      }
      batch.record(
        entry.original_index,
        verdict(
          entry.mutation,
          outcome,
          duration_ms=@async.now() - started,
          packages~,
          kills~,
        ),
      )
    },
    warm_worker=schemata.warm_worker,
    shared_build=schemata.direct_plan is Some(_),
  )
}
