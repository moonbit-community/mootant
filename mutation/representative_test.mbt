///|
test "representative changes only the returned key on equality" {
  let source =
    #|// 🐢
    #|pub fn equal_key(a : Key, b : Key) {
    #|  if a == b { Some((a, b)) } else { None }
    #|}
    #|fn insert(a : Key, b : Key) {
    #|  let c = a.compare(b)
    #|  if c == 0 { build(b, 23) } else { build(a, 22) }
    #|}
    #|fn retain(a : Key, b : Key) {
    #|  if 0 == a.compare(b) { b } else { a }
    #|}
  let rows = @mutation.scan("equal.mbt", source, enabled=g => {
      g == Representative
    }).mutations
  assert_eq(rows.map(r => (r.line, r.original, r.replacement)), [
    (3, "a", "b"),
    (7, "b", "a"),
    (10, "b", "a"),
  ])
  assert_true(rows[0].visibility is Public && rows[1].visibility is Private)
  assert_true(
    @mutation.apply_mutation(source, rows[0]).contains("Some((b, b))"),
  )
  assert_true(
    @mutation.apply_mutation(source, rows[1]).contains("build(a, 23)"),
  )
  assert_true(
    @mutation.scan("equal.mbt", source).mutations.all(m => {
      m.group != Representative
    }),
  )
}

///|
test "representative follows the checked step in both directions without changing the value" {
  let source =
    #|fn up(items : ArrayView[Key], lo : Int) {
    #|  let hi = for i = lo; i + 1 < items.length() && items[i].compare(items[i+1]) == 0; {
    #|    continue i + 1
    #|  } nobreak { i }
    #|  result.push(items[lo])
    #|}
    #|fn down(items : Array[(Key,String)], high : Int) {
    #|  let low = for j = high; j > 0 && items[j-1].0.compare(items[j].0) == 0; {
    #|    continue j - 1
    #|  } nobreak { j }
    #|  result.push((items[low].0, items[high].1))
    #|}
  let rows = @mutation.scan("bulk.mbt", source, enabled=g => g == Representative).mutations
  assert_eq(rows.map(r => (r.line, r.original, r.replacement)), [
    (5, "lo", "hi"),
    (11, "low", "high"),
  ])
  assert_true(
    @mutation.apply_mutation(source, rows[1]).contains(
      "result.push((items[high].0, items[high].1))",
    ),
  )
}

///|
test "representative requires equality along every step and the same indexed source" {
  let source =
    #|fn run(items : Array[Key], lo : Int) {
    #|  let hi = for i = lo; i+1 < n && items[i].compare(items[i+1]) == 0; {
    #|    continue i + 1
    #|  } nobreak { i }
    #|  result.push(items[lo])
    #|}
  for
    (old, new) in [
      ("== 0", "< 0"),
      ("&&", "||"),
      ("Array[Key]", "Array[Int]"),
      ("items[i+1]", "other[i+1]"),
      ("items[i+1]", "items[i+2]"),
      ("continue i + 1", "continue i - 1"),
      ("nobreak { i }", "nobreak { lo }"),
      ("push(items[lo])", "push(other[lo])"),
      ("push(items[lo])", "push(items[lo].1)"),
    ] {
    let rows = @mutation.scan("skip.mbt", source.replace(old~, new~), enabled=g => {
        g == Representative
      }).mutations
    assert_true(rows.is_empty(), msg=new)
  }
}

///|
test "representative links a stored pair to the lookup slot and the inserted key" {
  let source =
    #|fn add(index : Table, k : Key, v : Int) {
    #|  match index.get(k) {
    #|    Some(pos) => entries[pos] = (entries[pos].0, v)
    #|    None => entries.push((k, v))
    #|  }
    #|}
  let rows = @mutation.scan("slot.mbt", source, enabled=g => g == Representative).mutations
  assert_eq(rows.map(m => (m.original, m.replacement)), [
    ("entries[pos].0", "k"),
  ])
  for
    (old, new) in [
      ("entries[pos] =", "entries[other] ="),
      ("entries[pos].0", "items[pos].0"),
      ("entries[pos].0", "entries[pos].1"),
      ("entries.push", "items.push"),
      (
        "None => entries.push((k, v))", "None => { let k = new_key(); entries.push((k, v)) }",
      ),
      ("push((k,", "push((other,"),
    ] {
    assert_true(
      @mutation.scan("skip.mbt", source.replace(old~, new~), enabled=g => {
        g == Representative
      }).mutations.is_empty(),
      msg=new,
    )
  }
}

///|
test "representative follows a persistent slot through the guarded read and nested write" {
  let source =
    #|fn update(m : M, k : Key, v : Int) {
    #|  match m.index.get(k) {
    #|    Some(i) => {
    #|      guard! m.data.get(i) is Some(Some((old, _)))
    #|      { data: m.data.set(i, Some((old, v))), }
    #|    }
    #|    None => { data: m.data.push(Some((k,v))), }
    #|  }
    #|}
  let rows = @mutation.scan("persistent.mbt", source, enabled=g => {
      g == Representative
    }).mutations
  assert_eq(rows.map(m => (m.original, m.replacement)), [
    ("old", "({ let _ = old; k })"),
  ])
  for
    (old, new) in [
      ("get(i)", "get(j)"),
      ("m.data.set", "m.other.set"),
      ("set(i,", "set(j,"),
      ("old, v", "v, old"),
    ] {
    assert_true(
      @mutation.scan("skip.mbt", source.replace(old~, new~), enabled=g => {
        g == Representative
      }).mutations.is_empty(),
      msg=new,
    )
  }
}

///|
test "representative skips scalar copies, non-equality branches and shadowed arguments" {
  let source =
    #|fn plain(x : Int, y : Int) { if x == y { x } else { y } }
    #|fn ordered(x : Key, y : Key) { if x.compare(y) < 0 { x } else { y } }
    #|fn different(x : Key, y : Key) { if x != y { x } else { y } }
    #|fn hidden(x : Key, y : Key) { let x = another(); if x == y { x } else { y } }
    #|fn wrong_slot(x : Key, y : Key) { if x == y { (0, x) } else { (1, y) } }
    #|// turtles: skip
    #|fn skip(x : Key, y : Key) { if x == y { x } else { y } }
  let result = @mutation.scan("skip.mbt", source, enabled=g => {
    g == Representative
  })
  assert_true(result.mutations.is_empty())
  assert_eq(result.skipped_blocks.length(), 1)
}
