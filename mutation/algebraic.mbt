///|
/// Each template has laws of its own. Signature agreement is a necessary
/// condition, not evidence that a project intends those laws.
fn algebraic_replacements(
  params : @list.List[@syntax.Parameter],
  ret : @syntax.Type,
) -> Array[String] {
  guard params.length() == 1 || params.length() == 2 else { return [] }
  guard type_key(ret) is Some(key) else { return [] }
  let arguments = declared_parameters(params)
  guard arguments.length() == params.length() &&
    arguments.all(p => type_key(p.1) == Some(key)) else {
    return []
  }
  let names = arguments.map(p => p.0)
  // Unary identity is involutive and idempotent. Each binary projection
  // is associative and idempotent but need not be commutative.
  guard names is [x, y] else { return names }
  // Integer min/max and Boolean meet/join also preserve commutativity.
  // Do not assume an ordering on abstract types or floating-point NaNs.
  match key {
    "Int32" | "Int64" | "Int16" | "UInt32" | "UInt64" | "UInt16" | "Byte" =>
      [
        x,
        y,
        "if \{x} < \{y} { \{x} } else { \{y} }",
        "if \{x} > \{y} { \{x} } else { \{y} }",
      ]
    "Bool" => [x, y, "\{x} && \{y}", "\{x} || \{y}"]
    _ => names
  }
}

///|
/// Exclude direct identities, including a tuple or record reassembled
/// from the same parameter in the same order.
fn already_returns(expr : @syntax.Expr, name : String) -> Bool {
  match expr {
    Group(expr~, ..) | Return(return_value=Some(expr), ..) =>
      already_returns(expr, name)
    Ident(id~, ..) => id.name is Ident(name=param) && param == name
    Tuple(exprs~, ..) => {
      for i, item in exprs.to_array() {
        guard item
          is Field(record=Ident(id~, ..), accessor=Index(tuple_index~, ..), ..) &&
          id.name is Ident(name=param) &&
          param == name &&
          i == tuple_index else {
          return false
        }
      }
      !exprs.is_empty()
    }
    Record(fields~, ..) =>
      !fields.is_empty() &&
      fields.all(f => {
        f.expr is Field(record=Ident(id~, ..), accessor=Label(label), ..) &&
        id.name is Ident(name=param) &&
        param == name &&
        label.name == f.label.name
      })
    _ => false
  }
}

///|
fn AstCandidateVisitor::record_algebraic(
  self : AstCandidateVisitor,
  params : @list.List[@syntax.Parameter],
  ret : @syntax.Type?,
  body : @syntax.DeclBody,
) -> Unit {
  guard (self.enabled)(Algebraic) && ret is Some(ty) && body is DeclBody(expr~) else {
    return
  }
  for replacement in algebraic_replacements(params, ty) {
    if !already_returns(expr, replacement) {
      self.replace_expr(Algebraic, expr, replacement)
    }
  }
}
