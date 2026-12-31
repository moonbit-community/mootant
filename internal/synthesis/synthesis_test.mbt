///|
test "a shared distinguishing input beats two unrelated assertions" {
  let plan = @synthesis.Plan::new(
    "a1",
    "decide",
    [(None, Atom(Boolean)), (Some("flag"), Atom(Boolean))],
    Atom(Integer),
  ).unwrap()
  assert_true(plan.probe.contains("decide(false, flag=true)"))
  let observe = (values : Array[Int32]) => {
    let lines = ["unrelated stdout"]
    for i, value in values {
      lines.push("mootant:a1:\{i}=\{value}")
    }
    plan.read(lines.join("\r\n")).unwrap()
  }
  let original = observe([0, 0, 0, 0])
  let chosen = plan.select(original, {
    "first": observe([1, 0, 1, 0]),
    "second": observe([0, 1, 2, 0]),
    "same": original,
  })
  assert_eq(chosen.length(), 1)
  assert_eq(chosen[0].ids, ["first", "second"])
  assert_eq(chosen[0].expected, "0")
  assert_eq(chosen[0].call, "decide(false, flag=true)")
  let patch = chosen[0].patch("lib/core", "abc123").unwrap()
  assert_eq(patch.path, "lib/core/mootant_abc123_wbtest.mbt")
  assert_true(patch.diff.contains("--- /dev/null\n+++ b/" + patch.path))
  assert_true(patch.source.contains("assert_eq(decide(false, flag=true), 0)"))
  let added = patch.diff
    .split("\n")
    .filter(line => line.has_prefix("+") && !line.has_prefix("+++"))
    .map(line => line[1:].to_owned())
    .collect()
  assert_eq(added.join("\n") + "\n", patch.source)
  for pkg in ["..", "x/../a", ".git", "/absolute", "a\\b", "a\nb", "a//b"] {
    assert_true(chosen[0].patch(pkg, "a") is None)
  }
}

///|
test "greedy selection discards covered IDs and never reports an equivalent replay" {
  let plan = @synthesis.Plan::new(
    "p",
    "negate",
    [(None, Atom(Boolean))],
    Atom(Boolean),
  ).unwrap()
  let a = plan.read("mootant:p:0=true\nmootant:p:1=false").unwrap()
  let b = plan.read("mootant:p:0=false\nmootant:p:1=true").unwrap()
  let c = plan.read("mootant:p:0=true\nmootant:p:1=true").unwrap()
  let d = plan.read("mootant:p:0=false\nmootant:p:1=false").unwrap()
  let chosen = plan.select(a, { "both": b, "last": c, "first": d, "same": a })
  assert_eq(chosen.length(), 2)
  assert_eq(chosen[0].ids, ["both", "first"])
  assert_eq(chosen[1].ids, ["last"])
  assert_eq(chosen[1].expected, "false")
}

///|
test "integer boundaries, labelled parameters and typed QuickCheck seeds" {
  assert_eq(@synthesis.threshold("x ", " -11 {"), Some(-11))
  assert_eq(@synthesis.threshold("age ", " 18\n}"), Some(18))
  assert_eq(@synthesis.threshold("if 10 ", " n"), Some(10))
  assert_eq(@synthesis.threshold("x ", " y"), None)
  let plan = @synthesis.Plan::new(
    "abc",
    "tweak",
    [(None, Atom(Integer)), (Some("k"), Atom(Integer))],
    Atom(Integer),
    witnesses=[
      "(0, -1)", "(0, -1)", "(0, false)", "(1, 2); abort()", "(7, 999999999999999)",
      "true",
    ],
    boundaries=[18],
  ).unwrap()
  assert_true(plan.probe.contains("mootant:abc:0=\" + Json(tweak(0, k=-1))"))
  assert_eq(plan.probe.split("tweak(0, k=-1)").count(), 2)
  assert_true(plan.probe.contains("tweak(18, k=0)"))
  assert_false(
    plan.probe.contains("abort") ||
    plan.probe.contains("false") ||
    plan.probe.contains("999999"),
  )
  assert_true(@synthesis.Plan::new("x", "bad()", [], Atom(Integer)) is None)
  assert_true(
    @synthesis.Plan::new(
      "x",
      "f",
      [(Some("a = 1"), Atom(Boolean))],
      Atom(Boolean),
    )
    is None,
  )
  assert_true(@synthesis.scalar("Double") is None)
}

///|
test "malformed, duplicate, cross-plan and partial observations cannot produce patches" {
  let p = @synthesis.Plan::new("p", "answer", [], Atom(Integer)).unwrap()
  for
    raw in [
      "", "42", "mootant:p:0=null", "mootant:p:0=2.5", "mootant:p:0=2147483648",
      "mootant:q:0=1", "mootant:p:0=1\nmootant:p:0=2", "mootant:p:1=2", "mootant:p:0=\"1); abort()\"",
      "mootant:p:0=0); abort()",
    ] {
    assert_true(p.read(raw) is None)
  }
  let q = @synthesis.Plan::new("q", "f", [(None, Atom(Boolean))], Atom(Integer)).unwrap()
  assert_true(q.read("mootant:q:0=2") is None)
  let foreign = q.read("mootant:q:0=2\nmootant:q:1=1").unwrap()
  assert_true(
    p.select(p.read("mootant:p:0=1").unwrap(), { "x": foreign }).is_empty(),
  )
}

///|
test "strings stay escaped literals even when they look like MoonBit code" {
  let injected = "x\"); abort()\n\\{call()}"
  let plan = @synthesis.Plan::new(
    "s",
    "echo",
    [(None, Atom(Text))],
    Atom(Text),
    witnesses=[Json(injected).stringify()],
  ).unwrap()
  assert_true(plan.probe.contains("echo(" + injected.escape() + ")"))
  let rest = "\nmootant:s:1=\"\"\nmootant:s:2=\"a\"\nmootant:s:3=\"b\""
  let a = plan.read("mootant:s:0=" + Json(injected).stringify() + rest).unwrap()
  let b = plan.read("mootant:s:0=\"other\"" + rest).unwrap()
  let candidate = plan.select(a, { "edit": b })[0]
  assert_eq(candidate.expected, injected.escape())
  let patch = candidate.patch(".", "abc").unwrap()
  assert_eq(patch.source.split("\n").count(), 6)
}
