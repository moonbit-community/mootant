///|
/// Only transfer a payload when both tags take the same sequence of
/// field types, labels and mutability. Keep the original expressions.
fn compatible_payload(a : @syntax.ConstrDecl, b : @syntax.ConstrDecl) -> Bool {
  match (a.args, b.args) {
    (None, None) => true
    (Some(lhs), Some(rhs)) => {
      let right = rhs.to_array()
      guard lhs.length() == right.length() else { return false }
      for i, param in lhs.to_array() {
        let other = right[i]
        guard param.mut_ == other.mut_ &&
          param.label.map(l => l.name) == other.label.map(l => l.name) &&
          type_key(param.ty) is Some(key) &&
          type_key(other.ty) == Some(key) else {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn AstCandidateVisitor::exchange_tag(
  self : AstCandidateVisitor,
  declared : String,
  tag : @syntax.Expr,
  name : String,
) -> Unit {
  guard self.types.declarations.get(declared) is Some(Some(decl)) &&
    decl.components is Variant(tags) &&
    tags.find(c => c.name.name == name) is Some(original) else {
    return
  }
  for other in tags {
    if other.name.name != name &&
      !other.attrs.any(a => a.raw.has_prefix("#cfg")) &&
      compatible_payload(original, other) {
      self.replace_selector(Adt, tag, name, other.name.name)
    }
  }
}

///|
/// Only synthesize a payload if its declared type has an unambiguous,
/// closed scalar example. In particular, unknown and false are distinct.
fn branch_examples(ty : @syntax.Type) -> Array[String] {
  match type_key(ty) {
    Some("Bool") => ["false", "true"]
    Some("String") => ["\"\""]
    Some("Int32" | "Int64" | "Int16" | "UInt32" | "UInt64" | "UInt16" | "Byte") =>
      ["0"]
    Some("Unit" | "()") => ["()"]
    _ => []
  }
}

///|
fn AstCandidateVisitor::mutate_constructor(
  self : AstCandidateVisitor,
  expr : @syntax.Expr,
  expected : @syntax.Type,
) -> Unit {
  let (tag, args) = match expr {
    Constr(..) => (expr, [])
    Apply(func~, args~, ..) => (func, args.to_array())
    _ => return
  }
  guard tag is Constr(constr~, ..) else { return }
  let name = constr.name.name
  let (declared, types) = match expected {
    Option(ty~, ..) => ("Option", [ty])
    Name(constr_id~, tys~, ..) if constr_id.id is Ident(name~) =>
      (name, tys.to_array())
    _ => return
  }
  match constr.extra_info {
    NoExtraInfo => ()
    TypeName(t) if t.name is Ident(name~) && name == declared => ()
    _ => return
  }
  if self.types.declarations.contains(declared) {
    self.exchange_tag(declared, tag, name)
    return
  }
  // Dropping an argument must not erase a call, mutation or suspension.
  let simple = args is [arg] &&
    arg.kind is Positional &&
    arg.value is (Ident(..) | Constant(..) | Unit(..))
  match (declared, types, name) {
    ("Option", [ty], "None") if args.is_empty() =>
      for example in branch_examples(ty) {
        self.replace_selector(Adt, tag, name, "Some(\{example})")
      }
    ("Option", [_], "Some") if simple => self.replace_expr(Adt, expr, "None")
    ("Result", [ok, err], "Ok" | "Err") if args.length() == 1 => {
      let (other, target) = if name == "Ok" { ("Err", err) } else { ("Ok", ok) }
      if type_key(ok) is Some(key) && type_key(err) == Some(key) {
        self.replace_selector(Adt, tag, name, other)
      } else if simple {
        for example in branch_examples(target) {
          self.replace_expr(Adt, expr, "\{other}(\{example})")
        }
      }
    }
    _ => ()
  }
}

///|
/// Propagate the declared result type through value-producing positions
/// only. Scrutinees, patterns, guards and arguments are never edit sites.
fn AstCandidateVisitor::branch_values(
  self : AstCandidateVisitor,
  expr : @syntax.Expr,
  expected : @syntax.Type,
  in_branch : Bool,
) -> Unit {
  match expr {
    Match(cases~, ..) =>
      for arm in cases {
        self.branch_values(arm.body, expected, true)
      }
    If(ifso~, ifnot~, ..) => {
      self.branch_values(ifso, expected, true)
      if ifnot is Some(other) {
        self.branch_values(other, expected, true)
      }
    }
    Let(pattern~, expr~, body~, ..) => {
      if pattern is Constraint(ty~, ..) {
        self.branch_values(expr, ty, false)
      }
      self.branch_values(body, expected, in_branch)
    }
    LetMut(body~, ..)
    | LetFn(body~, ..)
    | LetAnd(body~, ..)
    | Guard(body~, ..)
    | Defer(body~, ..)
    | ErrDefer(body~, ..)
    | Sequence(last_expr=body, ..)
    | Group(expr=body, ..)
    | Return(return_value=Some(body), ..) =>
      self.branch_values(body, expected, in_branch)
    Constraint(expr~, ty~, ..) => self.branch_values(expr, ty, in_branch)
    Tuple(exprs~, ..) if expected is Tuple(tys~, ..) &&
      exprs.length() == tys.length() => {
      let elements = tys.to_array()
      for i, item in exprs.to_array() {
        self.branch_values(item, elements[i], in_branch)
      }
    }
    Record(fields~, ..) => {
      let shape = self.types.fields(expected)
      for field in fields {
        if field_type(shape, field.label.name) is Some(ty) {
          self.branch_values(field.expr, ty, in_branch)
        }
      }
    }
    Constr(..) | Apply(..) if in_branch =>
      self.mutate_constructor(expr, expected)
    _ => ()
  }
}

///|
fn AstCandidateVisitor::record_adt(
  self : AstCandidateVisitor,
  ret : @syntax.Type?,
  body : @syntax.DeclBody,
) -> Unit {
  guard (self.enabled)(Adt) && ret is Some(ty) && body is DeclBody(expr~) else {
    return
  }
  self.branch_values(expr, ty, false)
}
