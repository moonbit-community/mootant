///|
test "test synthesis is opt in and requires a real run" {
  assert_false(parse_args(["mootant"]).synthesize_tests)
  let c = parse_args(["mootant", "--agent", "--synthesize-tests"])
  assert_true(c.synthesize_tests && c.agent && !c.pbt_witness)
  assert_true(parse_args_fails(["mootant", "--list", "--synthesize-tests"]))
}

///|
fn example_patch() -> @synthesis.Patch {
  let plan = @synthesis.Plan::new("a", "enabled", [], Atom(Boolean)).unwrap()
  let base = plan.read("mootant:a:0=true").unwrap()
  let edited = plan.read("mootant:a:0=false").unwrap()
  plan.select(base, { "edit": edited })[0].patch("sub", "a").unwrap()
}

///|
test "a patch must kill its target by the new assertion alone" {
  let patch = example_patch()
  let kill : Kill = {
    pkg: "test/demo/sub",
    filename: patch.filename,
    index: 0,
    kind: Assertion,
    test_name: patch.name,
    counterexample: None,
  }
  assert_true(patch_replay_matches(patch, kill.pkg, false, Survived, None))
  assert_true(patch_replay_matches(patch, kill.pkg, true, Killed, Some([kill])))
  for outcome in [Timeout, Unviable, Survived, Killed] {
    assert_false(patch_replay_matches(patch, kill.pkg, true, outcome, None))
    assert_false(patch_replay_matches(patch, kill.pkg, true, outcome, Some([])))
  }
  for
    other in [
      { ..kill, pkg: "test/demo", },
      { ..kill, filename: "other_test.mbt", },
      { ..kill, index: 1, },
      { ..kill, kind: Property, },
      { ..kill, test_name: "other", },
    ] {
    assert_false(
      patch_replay_matches(patch, kill.pkg, true, Killed, Some([other])),
    )
    assert_false(
      patch_replay_matches(patch, kill.pkg, true, Killed, Some([kill, other])),
    )
  }
}

///|
async test "synthesis protects edited patches and sweeps only its own stale files" {
  let dir = @fs.tmpdir(prefix="mootant-patches")
  defer @async.protect_from_cancel(() => force_rmdir(dir))
  let r = report_test_result(Survived)
  let id = mutation_id(r.mutation)
  let patch = example_patch()
  let drafts : TestDrafts = { patches: Map([]), skipped: Map([]), }
  drafts.patches[id] = {
    patch,
    call: "enabled()",
    expected: "true",
    mutant_ids: [id],
  }
  let empty : TestDrafts = { patches: Map([]), skipped: Map([]), }
  let published = publish_test_patches(dir, [r], drafts)
  let path = path_join(dir, published.patches[0].path)
  assert_true(published.review_required && published.oracle == "observed")
  assert_eq(@fs.read_file(path).text(), patch.diff)
  ignore(publish_test_patches(dir, [], empty))
  assert_false(@fs.exists(path))
  ignore(publish_test_patches(dir, [r], drafts))
  @fs.write_file(path, "hand-edited\n")
  let preserved = publish_test_patches(dir, [r], drafts)
  assert_true(preserved.patches.is_empty())
  assert_eq(preserved.skipped.get(id), Some("output-protected"))
  ignore(publish_test_patches(dir, [], empty))
  assert_eq(@fs.read_file(path).text(), "hand-edited\n")
}

///|
async test "typed synthesis keeps unknown effects out of controlled probes" {
  let dir = @fs.tmpdir(prefix="mootant-shapes")
  defer @async.protect_from_cancel(() => force_rmdir(dir))
  write_index_module(dir)
  @fs.write_file(
    path_join(dir, "moon.pkg"),
    "import { \"moonbitlang/core/lazy\", }\n",
  )
  @fs.write_file(
    path_join(dir, "lib.mbt"),
    (
      #|pub(all) struct Row { value : Int; label : String }
      #|pub(all) struct Mutable { mut value : Int }
      #|pub(all) enum State { Empty; Full(Int) }
      #|pub fn copy(r : Row) -> Row { r }
      #|pub fn identity(m : Mutable) -> Mutable { m }
      #|pub fn state() -> State { Empty }
      #|pub fn items() -> Int { 42 }
      #|pub fn head(items : Array[Int]) -> Int? {
      #|  if items.is_empty() { None } else { Some(items[0]) }
      #|}
      #|pub fn noisy(items : Array[Int]) -> Int {
      #|  println("side effect")
      #|  items.length()
      #|}
      #|pub fn cached(f : () -> Int) -> () -> Int {
      #|  let box = @lazy.Lazy(f)
      #|  () => box.force()
      #|}
      #|pub fn loud(f : () -> Int) -> () -> Int {
      #|  let box = @lazy.Lazy(f)
      #|  () => { println("x"); box.force() }
      #|}
      #|pub fn accept(x : Bool) -> Int raise {
      #|  if x { 1 } else { fail("bad") }
      #|}
      #|pub fn unknown(x : Bool) -> Int raise {
      #|  if x { 1 } else { println("x"); fail("bad") }
      #|}
      #|pub fn repeat(x : Int) -> Int { repeat(x) }
      #|pub fn forward(x : Int, f : (Int) -> Int) -> Int { f(x) }
      #|pub fn indirectly_noisy() -> Int { noisy([1]) }
      #|
    ),
  )
  let index = build_module_index(dir)
  let pkg = index.pkgs["."]
  for name in ["head", "cached", "accept", "forward"] {
    let entry = pkg.fns[name]
    assert_true(synthesis_skip(index, entry) is None)
    assert_true(witness_eligible(index, entry) is Some(EffectsUnknown))
  }
  assert_true(pkg.fns["head"].edges.is_empty())
  for name in ["noisy", "loud", "unknown", "indirectly_noisy"] {
    assert_true(synthesis_skip(index, pkg.fns[name]) is Some(EffectsUnknown))
  }
  assert_true(synthesis_skip(index, pkg.fns["repeat"]) is Some(Recursive))
  assert_true(probe_shape(pkg, pkg.fns["copy"].ret.unwrap()) is Some(Record(_)))
  assert_true(probe_shape(pkg, pkg.fns["state"].ret.unwrap()) is Some(Tags(_)))
  assert_true(probe_shape(pkg, pkg.fns["identity"].ret.unwrap()) is None)
}
