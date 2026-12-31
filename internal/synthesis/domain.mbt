///|
/// Hints are typed facts about argument positions, never expressions or
/// expected outputs. The same constraints apply to witnesses and examples.
pub(all) enum Hint {
  NumberAt(Int32, Int64)
  TextAt(Int32, String)
  Nonzero(Int32)
  ShiftCount(Int32)
  Operands(Int32, Int32)
}

///|
priv struct InputDomain {
  types : Array[Shape]
  seeds : Array[Array[String]]
  nonzero : Array[Bool]
  shift : Array[Bool]
  pairs : Array[(Int32, Int32)]
}

///|
fn InputDomain::new(types : Array[Shape], hints : Array[Hint]) -> InputDomain {
  let size = types.length()
  let domain : InputDomain = {
    types,
    seeds: Array::makei(size, _ => []),
    nonzero: Array::make(size, false),
    shift: Array::make(size, false),
    pairs: [],
  }
  let numeric = i => {
    i >= 0 && i < size && types[i] is Atom(Integer | Unsigned | Octet)
  }
  let seed = (i : Int32, x : String) => {
    if domain.seeds[i].length() < 8 && !domain.seeds[i].contains(x) {
      domain.seeds[i].push(x)
    }
  }
  for hint in hints {
    match hint {
      NumberAt(i, n) if numeric(i) &&
        types[i] is Atom(t) &&
        n >= -2147483648L &&
        n <= 4294967295L =>
        for k in [n, n - 1L, n + 1L] {
          if t.number(k) is Some(x) {
            seed(i, x)
          }
        }
      TextAt(i, s) if i >= 0 &&
        i < size &&
        types[i] is Atom(Text) &&
        s.length() <= 256 => seed(i, s.escape())
      Nonzero(i) if numeric(i) => domain.nonzero[i] = true
      ShiftCount(i) if numeric(i) => domain.shift[i] = true
      Operands(i, j) if numeric(i) &&
        numeric(j) &&
        i != j &&
        !domain.pairs.contains((i, j)) => domain.pairs.push((i, j))
      _ => ()
    }
  }
  domain
}

///|
fn InputDomain::valid(self : InputDomain, i : Int32, x : String) -> Bool {
  if self.nonzero[i] && x is ("0" | "0U") {
    return false
  }
  if self.shift[i] {
    let n = @string.parse_int(x.trim_end(chars="U")) catch { _ => return false }
    return n >= 0 && n < 32
  }
  true
}

///|
fn InputDomain::accepts(self : InputDomain, row : Array[String]) -> Bool {
  for i, x in row {
    if !self.valid(i, x) {
      return false
    }
  }
  true
}

///|
/// Start from all the observed guard constants together, then vary one
/// guard at a time. For two operands, 3 and 5 have both overlapping and
/// disjoint bits. A second pair distinguishes quotient and remainder.
fn InputDomain::propose(
  self : InputDomain,
  defaults : Array[String],
  add : (Array[String]) -> Unit,
) -> Unit {
  let anchor = defaults.copy()
  for i, xs in self.seeds {
    for x in xs {
      if self.valid(i, x) {
        anchor[i] = x
        break
      }
    }
  }
  if self.seeds.any(xs => !xs.is_empty()) {
    add(anchor)
  }
  for (i, j) in self.pairs {
    guard self.types[i] is Atom(a) && self.types[j] is Atom(b) else { continue }
    for (l, r) in [(3L, 5L), (5L, 2L), (1L, 1L)] {
      let args = anchor.copy()
      args[i] = a.number(l).unwrap()
      args[j] = b.number(r).unwrap()
      add(args)
    }
  }
  for i, xs in self.seeds {
    for x in xs {
      let args = anchor.copy()
      args[i] = x
      add(args)
    }
  }
}
