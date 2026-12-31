///|
/// Closed shapes supplied by the AST adapter. There is no "source string"
/// escape hatch. An unrecognised type cannot introduce arbitrary code.
pub(all) enum Shape {
  Atom(Scalar)
  Pair(Scalar, Scalar)
  Optional(Scalar)
  Either(Scalar, Scalar)
  Sequence(Scalar)
  Record(Array[(String, Scalar)])
  Tags(Array[(String, Bool)])
  Thunk(Scalar)
  Mapping(Scalar, Scalar)
  Stream(Scalar)
}

///|
fn Scalar::examples(self : Scalar) -> Array[String] {
  match self {
    Integer => ["0", "-1", "1", "2"]
    Unsigned => ["0U", "1U", "2U", "3U", "255U", "4294967295U"]
    Octet => ["0", "1", "2", "3", "128", "255"]
    Boolean => ["false", "true"]
    Text => ["\"\"", "\"a\"", "\"b\""]
  }
}

///|
/// Keep one record field different at a time. This also exercises a custom
/// equality that ignores the very field we need to observe.
fn Shape::examples(self : Shape) -> Array[String] {
  match self {
    Atom(t) => t.examples()
    Pair(a, b) => {
      let x = a.examples()
      let y = b.examples()
      ["(\{x[0]}, \{y[1]})", "(\{x[1]}, \{y[0]})", "(\{x[0]}, \{y[0]})"]
    }
    Optional(t) => ["None"] + t.examples().map(x => "Some(\{x})")
    Either(a, b) => ["Ok(\{a.examples()[0]})", "Err(\{b.examples()[1]})"]
    Sequence(t) | Stream(t) => {
      let xs = t.examples()
      let list = if t is Integer { "[1, 2, 3]" } else { "[\{xs[0]}, \{xs[1]}]" }
      if self is Stream(_) {
        [list + ".iter()"]
      } else {
        [list, "[\{xs[1]}]", "[]"]
      }
    }
    Record(fields) => {
      guard fields.length() > 0 &&
        fields.length() <= 8 &&
        fields.all(f => identifier(f.0)) else {
        return []
      }
      let records = []
      for change in -1..<fields.length() {
        let entries = fields.mapi((i, f) => {
          let value = f.1.examples()[if i == change { 1 } else { 0 }]
          f.0 + ": " + value
        })
        records.push("{ " + entries.join(", ") + ", }")
      }
      records
    }
    Tags(tags) =>
      tags.filter_map(t => {
        if !t.1 && identifier(t.0) {
          Some(t.0)
        } else {
          None
        }
      })
    Thunk(_) | Mapping(_, _) => []
  }
}

///|
/// Observe enum tags by a bounded integer index, never by evaluating a
/// constructor name from stdout. Result uses an explicit discriminant.
fn Shape::encode(self : Shape, expr : String) -> String? {
  match self {
    Tags(tags) => {
      guard !tags.is_empty() &&
        tags.length() <= 32 &&
        tags.all(t => identifier(t.0)) else {
        return None
      }
      let arms = tags.mapi((i, t) => {
        t.0 + (if t.1 { "(_)" } else { "" }) + " => " + i.to_string()
      })
      Some("Json(match \{expr} { " + arms.join("; ") + " })")
    }
    Either(_, _) =>
      Some(
        "(match \{expr} { Ok(x) => Json([Json(0), Json(x)]); Err(x) => Json([Json(1), Json(x)]) })",
      )
    Atom(_) | Optional(_) | Pair(_, _) | Sequence(_) => Some("Json(\{expr})")
    _ => None
  }
}

///|
fn Shape::literal(self : Shape, value : Json) -> String? {
  match (self, value) {
    (Atom(t), v) => t.literal(v)
    (Pair(a, b), Array([x, y])) => {
      guard a.literal(x) is Some(l) && b.literal(y) is Some(r) else {
        return None
      }
      Some("(\{l}, \{r})")
    }
    (Optional(_), Null) => Some("None")
    (Optional(t), Array([x])) => t.literal(x).map(s => "Some(\{s})")
    (Either(t, _), Array([Number(0.0, ..), x])) =>
      t.literal(x).map(s => "Ok(\{s})")
    (Either(_, t), Array([Number(1.0, ..), x])) =>
      t.literal(x).map(s => "Err(\{s})")
    (Tags(tags), Number(n, ..)) if n >= 0 &&
      n < tags.length().to_double() &&
      n.to_int().to_double() == n => {
      let tag = tags[n.to_int()]
      Some(tag.0 + (if tag.1 { "(_)" } else { "" }))
    }
    (Sequence(t), Array(values)) if values.length() <= 16 => {
      let items = []
      for item in values {
        guard t.literal(item) is Some(s) else { return None }
        items.push(s)
      }
      Some("[" + items.join(", ") + "]")
    }
    _ => None
  }
}
