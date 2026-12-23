///|
test "unified_mutation_diff renders a single hunk with context" {
  let original = "line1\nline2\nline3\nline4\nline5\nline6\nline7\n"
  let mutated = "line1\nline2\nline3\nCHANGED\nline5\nline6\nline7\n"
  let diff = unified_mutation_diff("src/m.mbt", original, mutated)
  assert_true(diff.has_prefix("--- a/src/m.mbt\n+++ b/src/m.mbt\n"))
  assert_true(diff.contains("@@ -1,7 +1,7 @@"))
  assert_true(diff.contains("-line4"))
  assert_true(diff.contains("+CHANGED"))
  assert_true(diff.contains(" line3"))
}

///|
test "unified_mutation_diff clamps context at file edges" {
  let diff = unified_mutation_diff("m.mbt", "a\nb", "a\nc")
  assert_true(diff.contains("@@ -1,2 +1,2 @@"))
  assert_true(diff.contains("-b"))
  assert_true(diff.contains("+c"))
}

///|
test "inline insertion and deletion replace the whole source line" {
  for
    (before, after) in [
      ("x < 10", "x <= 10"),
      ("x >= 10", "x > 10"),
      ("a", "a\nb"),
    ] {
    let text = unified_mutation_diff(
      "m.mbt",
      "pre\n" + before + "\npost\n",
      "pre\n" + after + "\npost\n",
    )
    if after.contains("\n") {
      assert_true(text.contains(" a\n+b\n post\n"))
    } else {
      assert_true(
        text.contains("@@ -1,3 +1,3 @@\n pre\n-\{before}\n+\{after}\n post\n"),
      )
    }
  }
}

///|
test "diff preserves CRLF and distinguishes both unterminated final lines" {
  let text = unified_mutation_diff("m.mbt", "头\r\nx < 3", "头\r\nx <= 3")
  let marker = "\n\\ No newline at end of file\n"
  assert_true(text.contains(" 头\r\n-x < 3" + marker + "+x <= 3" + marker))
}
