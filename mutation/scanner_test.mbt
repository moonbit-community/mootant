///|
test "scan and apply use only explicit inputs" {
  let text = "///|\n// turtles: skip\nfn f() -> Bool { true }\n///|\nfn g(x : Int) -> Bool { x < 1 }\n"
  let result = @mutation.scan("sample.mbt", text, enabled=op => op == Boundary)
  assert_eq(result.skipped_blocks.length(), 1)
  assert_eq(result.mutations.length(), 1)
  let edit = result.mutations[0]
  assert_eq(edit.original, "<")
  assert_eq(
    @mutation.apply_mutation(text, edit),
    text.replace(old="<", new="<="),
  )
  assert_eq(@mutation.scan("sample.mbt", text).mutations[0].replacement, ">")
}
