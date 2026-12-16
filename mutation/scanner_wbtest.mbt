///|
test "mutation identity is explicitly deduplicated" {
  let source = "a + b"
  let bytes = @utf8.encode(source)
  let visitor = AstCandidateVisitor::{
    path: "sample.mbt",
    bytes,
    boundaries: @source.source_byte_boundaries(bytes),
    specs: operator_specs(),
    types: package_types([]),
    enabled: operator_group_default_enabled,
    seen: Map([]),
    skipped_starts: Map([]),
    skipped_blocks: [],
    trait_methods: Map([]),
    current_visibility: Private,
    mutations: [],
  }
  // Look the spec up by content so appending to the table cannot silently
  // change which operator this test records twice.
  let mut plus : OpSpec? = None
  for spec in operator_specs() {
    if spec.original == "+" && spec.replacement == "-" {
      plus = Some(spec)
    }
  }
  let plus = plus.unwrap()
  visitor.record(plus, 2, 3, 1, 3)
  visitor.record(plus, 2, 3, 1, 3)
  inspect(visitor.mutations.length(), content="1")
}

///|
test "per-file edits deduplicate by span and replacement" {
  let base : Mutation = {
    path: "a.mbt",
    start: 1,
    end: 2,
    line: 3,
    column: 4,
    group: Comparison,
    original: "x",
    replacement: "y",
    visibility: Private,
  }
  for
    changed in [
      { ..base, start: 0, },
      { ..base, end: 5, },
      { ..base, replacement: "z", },
    ] {
    assert_true(edit_key(base) != edit_key(changed))
  }
  assert_true(
    edit_key(base) ==
    edit_key({ ..base, line: 9, column: 9, group: Literal, original: "q", }),
  )
}
