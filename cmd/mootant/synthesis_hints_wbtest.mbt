///|
test "input constants preserve radix and unsigned range" {
  assert_eq(probe_int("0x40"), Some(64L))
  assert_eq(probe_int("0xFFFF_FFFFU"), Some(4294967295L))
  assert_eq(probe_int("0b1000"), Some(8L))
  assert_eq(probe_int("0o77"), Some(63L))
  assert_eq(probe_int("1_024"), Some(1024L))
  assert_eq(probe_int("1; abort()"), None)
}

///|
async test "probes identify the guarded parameter, match cases and possible mutant divisors" {
  let dir = @fs.tmpdir(prefix="mootant-hints")
  defer @async.protect_from_cancel(() => force_rmdir(dir))
  write_index_module(dir)
  let source =
    #|pub fn price(tier : String, label : String, value : Int) -> Int {
    #|  if tier == "gold" && 500 <= value { 10 } else { 0 }
    #|}
    #|pub fn code(x : Byte) -> Byte { x | 0x40 }
    #|pub fn special(x : String) -> Bool {
    #|  match x { "strict" => true; _ => false }
    #|}
    #|pub fn total(count : Int, price : Int) -> Int { count * price }
    #|pub fn shift(value : Int, n : Int) -> Int { value >> n }
    #|
  @fs.write_file(path_join(dir, "lib.mbt"), source)
  let pkg = build_module_index(dir).pkgs["."]
  let probe = (name : String, group : Array[MutationResult]) => {
    plan_test_probes(dir, pkg, pkg.fns[name], group, "p").unwrap().probe
  }
  let quote = probe("price", [])
  assert_true(quote.contains("price(\"gold\", \"\", 500)"))
  assert_false(quote.contains("price(\"\", \"gold\""))
  assert_true(probe("code", []).contains("code(64)"))
  assert_true(probe("special", []).contains("special(\"strict\")"))
  assert_false(probe("shift", []).contains(", -1)"))
  let pos = byte_offset_of(source, "*")
  let multiply = span_mutation("lib.mbt", pos, pos + 1, "*")
  let division = survived_result({ ..multiply, replacement: "/", })
  assert_true(probe("total", []).contains("total(0, 0)"))
  let safer = probe("total", [division])
  assert_true(safer.contains("total(3, 5)"))
  assert_false(safer.contains(", 0)"))
}
