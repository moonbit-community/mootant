///|
/// The adapter only works on the final survivors of a completed run. It
/// never revises a verdict, writes the checkout, or interprets a prior
/// report as executable code.
priv struct TestDrafts {
  patches : Map[String, VerifiedTest]
  skipped : Map[String, String]
}

///|
priv struct VerifiedTest {
  patch : @synthesis.Patch
  call : String
  expected : String
  mutant_ids : Array[String]
}

///|
priv struct SynthesisWorker {
  workspace : Workspace
  runtime : TestRuntime
}

///|
async fn SynthesisWorker::prepare(
  self : SynthesisWorker,
  edit : Mutation?,
  file : String,
  source : String,
) -> Unit {
  self.workspace.reset()
  if edit is Some(mutation) {
    self.workspace.apply(mutation)
  }
  @fs.write_file(
    path_join(self.workspace.root, file),
    source,
    create_mode=CreateNew,
  )
}

///|
/// The probe is only a search heuristic. A distinguishing return value
/// is never enough on its own to publish a patch.
async fn SynthesisWorker::observe(
  self : SynthesisWorker,
  plan : @synthesis.Plan,
  file : String,
  edit : Mutation?,
) -> @synthesis.Observations? {
  self.prepare(edit, file, plan.probe)
  let root = self.workspace.root
  let runtime = self.runtime
  guard run_moon_command(
      root,
      mutant_test_args(None) + ["--filter", plan.probe_name],
      runtime.test_timeout_ms,
      runtime.timeout_command,
      target=runtime.target,
      journal=runtime.journal,
      phase="synthesis-probe",
      mutant_id=edit.map(mutation_id),
    )
    is CommandSuccess &&
    read_moon_output(root) is Some(output) else {
    return None
  }
  plan.read(output)
}

///|
/// Reject timeouts, compilation failures, missing attribution and unrelated
/// failures. Use the complete test suite even after an --affected run.
fn patch_replay_matches(
  patch : @synthesis.Patch,
  package_name : String,
  mutated : Bool,
  outcome : Outcome,
  kills : Array[Kill]?,
) -> Bool {
  if !mutated {
    return outcome == Survived
  }
  guard outcome == Killed && kills is Some([kill]) else { return false }
  kill.pkg == package_name &&
  kill.filename == patch.filename &&
  kill.test_name == patch.name &&
  kill.index == 0 &&
  kill.kind == Assertion
}

///|
async fn SynthesisWorker::verify(
  self : SynthesisWorker,
  patch : @synthesis.Patch,
  package_name : String,
  edit : Mutation?,
) -> Bool {
  for _ in 0..<2 {
    self.prepare(edit, patch.path, patch.source)
    let (outcome, _, kills) = self.runtime.classify(
      self.workspace.root,
      None,
      mutant_id=edit.map(mutation_id),
      phase=if edit is Some(_) {
        "synthesis-mutant"
      } else {
        "synthesis-baseline"
      },
    )
    if !patch_replay_matches(
        patch,
        package_name,
        edit is Some(_),
        outcome,
        kills,
      ) {
      return false
    }
  }
  true
}

///|
async fn plan_test_probes(
  reference : String,
  pkg : PkgIndex,
  entry : FnInfo,
  group : Array[MutationResult],
  token : String,
) -> @synthesis.Plan? {
  let witnesses = []
  let boundaries = []
  let bytes = @fs.read_file(path_join(reference, entry.file)).binary()
  for r in group {
    if r.witness is Some(w) && w != "none" {
      witnesses.push(w)
    }
    let m = r.mutation
    if m.group is (Boundary | Comparison) &&
      m.start >= 0 &&
      m.end <= bytes.length() {
      let left = @utf8.decode_lossy(bytes[(m.start - 32).max(0):m.start])
      let right = @utf8.decode_lossy(
        bytes[m.end:(m.end + 32).min(bytes.length())],
      )
      if @synthesis.threshold(left, right) is Some(n) {
        boundaries.push(n)
      }
    }
  }
  let parameters = []
  for p in entry.params {
    guard probe_shape(pkg, p.ty) is Some(ty) else { return None }
    parameters.push((p.label, ty))
  }
  guard entry.ret is Some(ret) && probe_shape(pkg, ret) is Some(output) else {
    return None
  }
  @synthesis.Plan::new(
    token,
    entry.name,
    parameters,
    output,
    witnesses~,
    boundaries~,
    hints=probe_hints(entry, group),
    raises=entry.raises,
  )
}

///|
async fn SynthesisWorker::analyze(
  self : SynthesisWorker,
  pkg : PkgIndex,
  entry : FnInfo,
  group : Array[MutationResult],
  drafts : TestDrafts,
) -> Unit {
  let reference = self.workspace.reference
  let token = mutation_id(group[0].mutation)[2:].to_owned()
  let skip = (reason : String) => {
    for r in group {
      drafts.skipped[mutation_id(r.mutation)] = reason
    }
  }
  guard @synthesis.safe_package(entry.pkg) else {
    return skip("unsupported-path")
  }
  guard module_name_of(reference) is Some(module_name) else {
    return skip("unknown-module")
  }
  let package_name = if entry.pkg == "." {
    module_name
  } else {
    module_name + "/" + entry.pkg
  }
  guard plan_test_probes(reference, pkg, entry, group, token) is Some(plan) else {
    return skip("unsupported-signature")
  }
  let file = path_join(entry.pkg, "mootant_probe_\{token}_wbtest.mbt")
  guard output_kind(path_join(reference, file)) is Unknown else {
    return skip("file-exists")
  }
  guard self.observe(plan, file, None) is Some(original) else {
    return skip("probe-failed")
  }
  let observations = Map([])
  let edits = Map([])
  for r in group {
    let id = mutation_id(r.mutation)
    edits[id] = r.mutation
    if self.observe(plan, file, Some(r.mutation)) is Some(values) {
      observations[id] = values
      drafts.skipped[id] = "no-distinguishing-input"
    } else {
      drafts.skipped[id] = "probe-failed"
    }
  }
  for candidate in plan.select(original, observations) {
    let suffix = fingerprint_text(entry.pkg + "\u{0}" + candidate.call)
    guard candidate.patch(entry.pkg, suffix) is Some(patch) else { continue }
    let failure = if !(output_kind(path_join(reference, patch.path)) is Unknown) {
      Some("file-exists")
    } else if !self.verify(patch, package_name, None) {
      Some("baseline-replay-failed")
    } else {
      None
    }
    let ids = []
    for id in candidate.ids {
      if failure is Some(reason) {
        drafts.skipped[id] = reason
      } else if self.verify(patch, package_name, Some(edits[id])) {
        ids.push(id)
        drafts.skipped.remove(id)
      } else {
        drafts.skipped[id] = "mutant-replay-failed"
      }
    }
    guard !ids.is_empty() else { continue }
    drafts.patches[ids[0]] = {
      patch,
      call: candidate.call,
      expected: candidate.expected,
      mutant_ids: ids,
    }
  }
}

///|
async fn synthesize_tests(
  temp : String,
  reference : String,
  results : Array[MutationResult],
  index : ModuleIndex,
  runtime : TestRuntime,
) -> TestDrafts {
  let drafts : TestDrafts = { patches: Map([]), skipped: Map([]), }
  let groups : Map[String, (FnInfo, Array[MutationResult])] = Map([])
  for r in results {
    guard r.outcome == Survived else { continue }
    let id = mutation_id(r.mutation)
    guard enclosing_fn(index, r.mutation) is Some(entry) else {
      drafts.skipped[id] = "no-function"
      continue
    }
    if synthesis_skip(index, entry) is Some(reason) {
      drafts.skipped[id] = witness_skip_name(reason)
      continue
    }
    if r.witness_skipped == Some("nondeterministic") {
      drafts.skipped[id] = "nondeterministic"
      continue
    }
    let key = fn_node(entry.file, entry.name)
    match groups.get(key) {
      Some((_, group)) => group.push(r)
      None => groups[key] = (entry, [r])
    }
  }
  guard !groups.is_empty() else { return drafts }
  progress(
    runtime.journal,
    "Synthesizing tests for \{groups.length()} function(s) ...",
  )
  let root = path_join(temp, "synthesis")
  @fs.mkdir(root)
  copy_tree(reference, reference, root)
  let worker : SynthesisWorker = {
    workspace: Workspace::capture(root, reference),
    runtime,
  }
  for _, pair in groups {
    worker.analyze(index.pkgs[pair.0.pkg], pair.0, pair.1, drafts)
  }
  drafts
}
