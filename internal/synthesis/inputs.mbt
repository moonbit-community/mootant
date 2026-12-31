///|
/// An allowlist for both sides of a probe. Neither diagnostic output nor
/// witness text is ever spliced into a test as MoonBit code.
pub(all) enum Scalar {
  Integer
  Boolean
  Text
}

///|
pub fn scalar(ty : String) -> Scalar? {
  match ty {
    "Int" | "Int32" => Some(Integer)
    "Bool" => Some(Boolean)
    "String" => Some(Text)
    _ => None
  }
}

///|
fn Scalar::literal(self : Scalar, value : Json) -> String? {
  match (self, value) {
    (Integer, Number(n, ..)) if n >= -2147483648.0 &&
      n <= 2147483647.0 &&
      n.to_int().to_double() == n => Some(n.to_int().to_string())
    (Boolean, True) => Some("true")
    (Boolean, False) => Some("false")
    (Text, String(s)) if s.length() <= 256 => Some(s.escape())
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
) -> Array[Array[String]] {
  let rows : Array[Array[String]] = []
  let add = (row : Array[String]) => {
    if rows.length() < 32 && !rows.contains(row) {
      rows.push(row)
    }
  }
  for text in witnesses {
    if parse_witness(types, text) is Some(args) {
      add(args)
    }
  }
  let choices = types.map(t => t.examples())
  guard choices.all(xs => !xs.is_empty()) else { return [] }
  let defaults = choices.map(xs => xs[0])
  let vary = (i : Int32, value : String) => {
    let args = defaults.copy()
    args[i] = value
    add(args)
  }
  for n in boundaries {
    for i, ty in types {
      if ty is Atom(Integer) {
        vary(i, n.to_string())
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
