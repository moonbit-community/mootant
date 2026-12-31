///|
/// An allowlist for both sides of a probe. Neither diagnostic output nor
/// witness text is ever spliced into a test as MoonBit code.
pub(all) enum Scalar {
  Integer
  Unsigned
  Octet
  Boolean
  Text
}

///|
pub fn scalar(ty : String) -> Scalar? {
  match ty {
    "Int" | "Int32" => Some(Integer)
    "UInt" | "UInt32" => Some(Unsigned)
    "Byte" => Some(Octet)
    "Bool" => Some(Boolean)
    "String" => Some(Text)
    _ => None
  }
}

///|
fn Scalar::literal(self : Scalar, value : Json) -> String? {
  match (self, value) {
    (Integer | Unsigned | Octet, Number(n, ..)) if n >= -2147483648.0 &&
      n <= 4294967295.0 &&
      n.to_int64().to_double() == n => self.number(n.to_int64())
    (Boolean, True) => Some("true")
    (Boolean, False) => Some("false")
    (Text, String(s)) if s.length() <= 256 => Some(s.escape())
    _ => None
  }
}

///|
fn Scalar::number(self : Scalar, n : Int64) -> String? {
  match self {
    Integer if n >= -2147483648L && n <= 2147483647L => Some(n.to_string())
    Unsigned if n >= 0L && n <= 4294967295L => Some(n.to_string() + "U")
    Octet if n >= 0L && n <= 255L => Some(n.to_string())
    _ => None
  }
}

///|
fn identifier(s : String) -> Bool {
  !s.is_empty() &&
  s.iter().all(c => c.is_ascii_alphabetic() || c.is_ascii_digit() || c == '_')
}

///|
/// Accept only a flat tuple (or single value) of supported scalars. Reject
/// incomplete QuickCheck pretty-prints rather than guessing the arguments.
fn parse_witness(types : Array[Shape], text : String) -> Array[String]? {
  guard !types.is_empty() &&
    types.all(t => t is Atom(_)) &&
    text.length() <= 2048 else {
    return None
  }
  let payload = if types.length() == 1 {
    text
  } else {
    guard text.has_prefix("(") && text.has_suffix(")") else { return None }
    text[1:text.length() - 1].to_owned()
  }
  guard (@json.parse("[" + payload + "]") catch { _ => return None })
    is Array(values) &&
    values.length() == types.length() else {
    return None
  }
  let inputs = []
  for i, ty in types {
    guard ty.literal(values[i]) is Some(arg) else { return None }
    inputs.push(arg)
  }
  Some(inputs)
}

///|
/// Use small, deterministic probes even without QuickCheck. A nearby integer
/// is a search hint, never evidence of what the return value should be.
fn samples(
  types : Array[Shape],
  witnesses : Array[String],
  boundaries : Array[Int32],
  hints : Array[Hint],
) -> Array[Array[String]] {
  let domain = InputDomain::new(types, hints)
  let rows : Array[Array[String]] = []
  let add = (row : Array[String]) => {
    if rows.length() < 32 && domain.accepts(row) && !rows.contains(row) {
      rows.push(row)
    }
  }
  for text in witnesses {
    if parse_witness(types, text) is Some(args) {
      add(args)
    }
  }
  let choices = types.mapi((i, t) => {
    t.examples().filter(x => domain.valid(i, x))
  })
  guard choices.all(xs => !xs.is_empty()) else { return [] }
  let defaults = choices.map(xs => xs[0])
  domain.propose(defaults, add)
  let vary = (i : Int32, value : String) => {
    let args = defaults.copy()
    args[i] = value
    add(args)
  }
  for n in boundaries {
    for i, ty in types {
      if ty is Atom(t) && t.number(n.to_int64()) is Some(x) {
        vary(i, x)
      }
    }
  }
  add(defaults)
  for i, xs in choices {
    for x in xs {
      vary(i, x)
    }
  }
  add(choices.map(xs => xs.get(1).unwrap_or(xs[0])))
  // One false input among true ones reaches guards such as a && b && !c.
  if types.filter(t => t is Atom(Boolean)).length() >= 3 {
    let all_true = types.mapi((i, t) => {
      if t is Atom(Boolean) {
        "true"
      } else {
        defaults[i]
      }
    })
    add(all_true)
    for i, ty in types {
      if ty is Atom(Boolean) {
        let args = all_true.copy()
        args[i] = "false"
        add(args)
      }
    }
  }
  rows
}

///|
/// Extract a decimal adjacent to an edited comparison, e.g. x < -11 or 18 <= x.
/// Only parsed numbers leave this function, even for compound expressions.
pub fn threshold(left : String, right : String) -> Int32? {
  let rhs = right.trim()
  let lhs = left.trim()
  let mut end = if rhs.has_prefix("-") { 1 } else { 0 }
  while end < rhs.length() && rhs[end] >= '0' && rhs[end] <= '9' {
    end += 1
  }
  let mut start = lhs.length()
  while start > 0 && lhs[start - 1] >= '0' && lhs[start - 1] <= '9' {
    start -= 1
  }
  if start > 0 && lhs[start - 1] == '-' {
    start -= 1
  }
  for raw in [rhs[:end], lhs[start:]] {
    let n = @string.parse_int(raw.to_owned()) catch { _ => continue }
    return Some(n)
  }
  None
}
