///|
fn distinguish(
  plan : @synthesis.Plan,
  baseline : Array[String],
  mutant : Array[String],
) -> @synthesis.Patch raise {
  let observations = (values : Array[String]) => {
    let text = values.mapi((i, x) => "mootant:t:\{i}=\{x}").join("\n")
    guard plan.read(text) is Some(values) else {
      fail("invalid observations: " + text)
    }
    values
  }
  guard plan.select(observations(baseline), { "one": observations(mutant) })
    is [candidate] &&
    candidate.patch(".", "test") is Some(patch) else {
    fail("expected exactly one patch")
  }
  assert_eq(
    patch.diff
    .split("\n")
    .filter(line => line.has_prefix("+") && !line.has_prefix("+++"))
    .map(line => line[1:].to_owned())
    .collect()
    .join("\n") +
    "\n",
    patch.source,
  )
  patch
}

///|
test "distinguish absence from false and preserve Result discriminants" {
  let known = @synthesis.Plan::new(
    "t",
    "known",
    [(None, Atom(Boolean))],
    Optional(Boolean),
  ).unwrap()
  let patch = distinguish(known, ["null", "[true]"], ["[false]", "[true]"])
  assert_eq(patch.assertion, "assert_eq(known(false), None)")
  assert_true(known.read("mootant:t:0=false\nmootant:t:1=[true]") is None)
  let parse = @synthesis.Plan::new("t", "parse", [], Either(Text, Text)).unwrap()
  let changed = distinguish(parse, ["[1,\"bad\"]"], ["[0,\"bad\"]"])
  assert_eq(changed.assertion, "assert_eq(parse(), Err(\"bad\"))")
  assert_true(parse.read("mootant:t:0=[2,\"bad\"]") is None)
  assert_true(parse.read("mootant:t:0=[0,42]") is None)
}

///|
test "constructor names come only from declarations and payloads are ignored for tag tests" {
  let shape : @synthesis.Shape = Tags([("Ready", false), ("More", true)])
  let f = @synthesis.Plan::new("t", "state", [], shape).unwrap()
  assert_eq(
    distinguish(f, ["1"], ["0"]).assertion,
    "assert_true(state() is More(_))",
  )
  assert_true(f.read("mootant:t:0=2") is None)
  assert_true(f.read("mootant:t:0=\"More(42)\"") is None)
  assert_true(
    @synthesis.Plan::new("t", "state", [], Tags([("A); abort()", false)]))
    is None,
  )
}

///|
test "compare a projected field even if the record has no Eq instance" {
  let row : @synthesis.Shape = Record([("rank", Integer), ("label", Text)])
  let f = @synthesis.Plan::new("t", "current", [], row).unwrap()
  let patch = distinguish(f, ["0", "\"first\""], ["0", "\"last\""])
  assert_eq(patch.assertion, "assert_eq(current().label, \"first\")")
  assert_true(
    @synthesis.Plan::new("t", "f", [], Record([("x; abort()", Integer)]))
    is None,
  )
  let pair = @synthesis.Plan::new(
    "t",
    "swap",
    [(None, Pair(Integer, Integer))],
    Pair(Integer, Integer),
  ).unwrap()
  let swapped = distinguish(pair, ["[-1,0]", "[0,-1]", "[0,0]"], [
    "[0,-1]", "[-1,0]", "[0,0]",
  ])
  assert_eq(swapped.assertion, "assert_eq(swap((0, -1)), (-1, 0))")
}

///|
test "record callback visit order and count without inspecting the returned value" {
  let f = @synthesis.Plan::new(
    "t",
    "fold",
    [
      (None, Atom(Integer)),
      (None, Atom(Integer)),
      (None, Mapping(Integer, Integer)),
    ],
    Pair(Integer, Integer),
  ).unwrap()
  let reversed = distinguish(f, ["[1,2]"], ["[2,1]"])
  assert_true(reversed.source.contains("ignore(fold(1, 2, callback))"))
  assert_eq(reversed.assertion, "assert_eq(seen, [1, 2])")
  let init = @synthesis.Plan::new(
    "t",
    "defer_call",
    [(None, Thunk(Integer))],
    Thunk(Integer),
  ).unwrap()
  let eager = distinguish(init, ["0"], ["1"])
  assert_true(eager.source.contains("calls.val += 1"))
  assert_eq(eager.assertion, "assert_eq(calls.val, 0)")
  let find = @synthesis.Plan::new(
    "t",
    "find",
    [(None, Stream(Integer)), (None, Mapping(Integer, Boolean))],
    Atom(Boolean),
  ).unwrap()
  let extra = distinguish(find, ["[1]", "[1,2,3]"], ["[1,2]", "[1,2,3]"])
  assert_true(extra.source.contains("find([1, 2, 3].iter(), callback)"))
  assert_eq(extra.assertion, "assert_eq(seen, [1])")
  assert_true(find.read("mootant:t:0=[\"x\"]\nmootant:t:1=[]") is None)
  assert_true(
    @synthesis.Plan::new(
      "t",
      "f",
      [(None, Thunk(Integer)), (None, Thunk(Integer))],
      Atom(Integer),
    )
    is None,
  )
}

///|
test "a throwing branch is observed separately from its normal return value" {
  let f = @synthesis.Plan::new(
    "t",
    "require_flag",
    [(None, Atom(Boolean))],
    Atom(Integer),
    raises=true,
  ).unwrap()
  let patch = distinguish(f, ["null", "[1]"], ["[1]", "[1]"])
  assert_true(
    patch.source.contains("Some(require_flag(false)) catch { _ => None }"),
  )
  assert_eq(patch.assertion, "assert_eq(result, None)")
}
