///|
test "masks and unsigned results preserve all 32 bits, including a high bit" {
  let p = @synthesis.Plan::new(
    "p",
    "mask",
    [(None, Atom(Unsigned))],
    Atom(Unsigned),
    hints=[NumberAt(0, 2147483648L)],
  ).unwrap()
  assert_true(p.probe.contains("mask(2147483648U)"))
  assert_true(p.probe.contains("mask(2147483647U)"))
  let result = @synthesis.Plan::new("u", "all", [], Atom(Unsigned)).unwrap()
  let hi = result.read("mootant:u:0=4294967295").unwrap()
  let lo = result.read("mootant:u:0=0").unwrap()
  assert_eq(result.select(hi, { "a": lo })[0].expected, "4294967295U")
  for text in ["-1", "4294967296", "0.5", "\"1U\""] {
    assert_true(result.read("mootant:u:0=" + text) is None)
  }
  let byte = @synthesis.Plan::new("b", "first_byte", [], Atom(Octet)).unwrap()
  assert_true(byte.read("mootant:b:0=255") is Some(_))
  assert_true(byte.read("mootant:b:0=256") is None)
}

///|
test "filters apply to generated pairs, boundaries and QuickCheck witnesses" {
  let plan = @synthesis.Plan::new(
    "p",
    "divide",
    [(None, Atom(Integer)), (None, Atom(Integer))],
    Atom(Integer),
    hints=[Operands(0, 1), Nonzero(1), NumberAt(1, 0L)],
    boundaries=[0],
    witnesses=["(9, 0)", "(7, 2)"],
  ).unwrap()
  assert_true(plan.probe.contains("divide(7, 2)"))
  assert_true(plan.probe.contains("divide(3, 5)"))
  assert_true(plan.probe.contains("divide(0, "))
  assert_false(plan.probe.contains(", 0)"))
  let shift = @synthesis.Plan::new(
    "p",
    "shift",
    [(None, Atom(Integer)), (None, Atom(Integer))],
    Atom(Integer),
    hints=[ShiftCount(1), Operands(0, 1)],
    boundaries=[32],
    witnesses=["(1, -1)", "(1, 32)", "(1, 31)"],
  ).unwrap()
  assert_true(shift.probe.contains("shift(1, 31)"))
  assert_false(shift.probe.contains(", -1)") || shift.probe.contains(", 32)"))
}

///|
test "combined guards use typed inputs, escaped text and bounded neighbors" {
  let p = @synthesis.Plan::new(
    "p",
    "discount",
    [(None, Atom(Text)), (None, Atom(Integer))],
    Atom(Integer),
    hints=[
      TextAt(0, "gold"),
      NumberAt(1, 500L),
      TextAt(0, "x\"); abort()\n"),
      TextAt(1, "unsafe"),
      Nonzero(8),
    ],
  ).unwrap()
  assert_true(p.probe.contains("discount(\"gold\", 500)"))
  assert_true(p.probe.contains("discount(\"gold\", 499)"))
  assert_true(p.probe.contains("discount(\"gold\", 501)"))
  assert_false(p.probe.contains("unsafe") || p.probe.contains("abort()\n"))
  let flags = @synthesis.Plan::new(
    "p",
    "allow",
    Array::make(3, (None, Atom(Boolean))),
    Atom(Boolean),
  ).unwrap()
  assert_true(flags.probe.contains("allow(true, true, false)"))
  let max = @synthesis.Plan::new(
    "m",
    "many",
    Array::make(8, (None, Atom(Integer))),
    Atom(Integer),
    hints=Array::makei(80, i => NumberAt(i % 8, i.to_int64())),
  ).unwrap()
  assert_eq(max.probe.split("println(").count(), 33)
}
