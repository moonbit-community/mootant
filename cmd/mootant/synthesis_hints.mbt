///|
/// Translate syntax into data for the input sampler. Hints are per
/// parameter, so the literal in kind == "vip" cannot become another
/// string argument, and the divisor of x % y constrains y alone.
priv struct ProbeHints {
  positions : Map[String, Int32]
  may_divide : Bool
  hints : Array[@synthesis.Hint]
}

///|
fn probe_int(raw : String) -> Int64? {
  let s = raw.trim_end(chars="uU")
  let n = try {
    if s.has_prefix("0x") || s.has_prefix("0X") {
      @string.parse_int64(s[2:], radix=16)
    } else if s.has_prefix("0b") || s.has_prefix("0B") {
      @string.parse_int64(s[2:], radix=2)
    } else if s.has_prefix("0o") || s.has_prefix("0O") {
      @string.parse_int64(s[2:], radix=8)
    } else {
      @string.parse_int64(s)
    }
  } catch {
    _ => return None
  }
  Some(n)
}

///|
fn ProbeHints::constant(
  self : ProbeHints,
  i : Int32,
  c : @syntax.Constant,
) -> Unit {
  match c {
    Int(raw) | UInt(raw) =>
      if probe_int(raw) is Some(n) {
        self.hints.push(NumberAt(i, n))
      }
    String(s) => self.hints.push(TextAt(i, s))
    _ => ()
  }
}

///|
fn probe_operand(e : @syntax.Expr) -> @syntax.Expr {
  match e {
    Group(expr~, ..) | Constraint(expr~, ..) => probe_operand(expr)
    other => other
  }
}

///|
fn ProbeHints::position(self : ProbeHints, e : @syntax.Expr) -> Int32? {
  guard e is Ident(id~, ..) && id.name is Ident(name~) else { return None }
  self.positions.get(name)
}

///|
fn ProbeHints::value(
  self : ProbeHints,
  pos : Int32?,
  rhs : @syntax.Expr,
) -> Unit {
  guard pos is Some(i) else { return }
  match rhs {
    Constant(c~, ..) => self.constant(i, c)
    Unary(op~, expr=Constant(c=Int(raw), ..), ..) if op.name is Ident(name="-") =>
      if probe_int(raw) is Some(n) && n >= 0L {
        self.hints.push(NumberAt(i, -n))
      }
    _ => ()
  }
}

///|
impl @syntax.IterVisitor for ProbeHints with fn visit_Expr(self, expr) {
  match expr {
    Infix(op~, lhs~, rhs~, ..) if op.name is Ident(name~) => {
      let left = probe_operand(lhs)
      let right = probe_operand(rhs)
      let a = self.position(left)
      let b = self.position(right)
      if b is Some(j) {
        if name is ("/" | "%") || (name == "*" && self.may_divide) {
          self.hints.push(Nonzero(j))
        }
        if name is ("<<" | ">>") {
          self.hints.push(ShiftCount(j))
        }
      }
      match name {
        "==" | "!=" | "<" | "<=" | ">" | ">=" | "&" | "|" | "^" => {
          self.value(a, right)
          self.value(b, left)
        }
        _ => ()
      }
      if a is Some(i) &&
        b is Some(j) &&
        name is ("&" | "|" | "^" | "<<" | ">>" | "%" | "/" | "*" | "+" | "-") {
        self.hints.push(Operands(i, j))
      }
    }
    Match(expr=scrutinee, cases~, ..) =>
      if self.position(probe_operand(scrutinee)) is Some(i) {
        for branch in cases {
          if branch.pattern is Constant(c~, ..) {
            self.constant(i, c)
          }
        }
      }
    _ => ()
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}

///|
fn probe_hints(
  entry : FnInfo,
  group : Array[MutationResult],
) -> Array[@synthesis.Hint] {
  guard entry.body is DeclBody(expr~) else { return [] }
  let visitor : ProbeHints = {
    positions: Map([]),
    may_divide: group.any(r => {
      r.mutation.original == "*" && r.mutation.replacement == "/"
    }),
    hints: [],
  }
  for i, p in entry.params {
    if p.name != "_" {
      visitor.positions[p.name] = i
    }
  }
  @syntax.IterVisitor::visit_Expr(visitor, expr)
  visitor.hints
}
