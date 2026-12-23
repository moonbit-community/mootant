///|
/// Trim equal *lines*, including their terminators. Trimming equal bytes
/// would turn an inline insertion (e.g. < to <=) into a whole-line addition.
fn unified_mutation_diff(
  path : String,
  original_source : String,
  mutated_source : String,
) -> String raise {
  let old = @utf8.encode(original_source)
  let new = @utf8.encode(mutated_source)
  let a = diff_source_lines(old)
  let b = diff_source_lines(new)
  let same = (i : Int32, j : Int32) => {
    old[a[i].start:a[i].end] == new[b[j].start:b[j].end]
  }
  let mut first = 0
  while first < a.length() && first < b.length() && same(first, first) {
    first += 1
  }
  let mut left = a.length()
  let mut right = b.length()
  while left > first && right > first && same(left - 1, right - 1) {
    left -= 1
    right -= 1
  }
  let start = if first > 3 { first - 3 } else { 0 }
  let tail = if a.length() - left > 3 { 3 } else { a.length() - left }
  let range = (end : Int32) => {
    let count = end + tail - start
    let line = if count == 0 { start } else { start + 1 }
    "\{line},\{count}"
  }
  let out = @buffer.Buffer()
  out.write_string_utf8("--- a/\{path}\n+++ b/\{path}\n")
  out.write_string_utf8("@@ -\{range(left)} +\{range(right)} @@\n")
  let emit = (prefix : Byte, bytes : Bytes, line : DiffSourceLine) => {
    out.write_byte(prefix)
    out.write_bytesview(bytes[line.start:line.end])
    if !line.has_newline {
      out.write_string_utf8("\n\\ No newline at end of file\n")
    }
  }
  for i in start..<first {
    emit(b' ', old, a[i])
  }
  for i in first..<left {
    emit(b'-', old, a[i])
  }
  for i in first..<right {
    emit(b'+', new, b[i])
  }
  for i in left..<(left + tail) {
    emit(b' ', old, a[i])
  }
  @utf8.decode(out.to_bytes())
}
