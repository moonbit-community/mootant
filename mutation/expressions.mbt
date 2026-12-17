///|
fn AstCandidateVisitor::expr_text(
  self : AstCandidateVisitor,
  expr : @syntax.Expr,
) -> String {
  let (start, end) = @source.loc_bytes(self.boundaries, expr.loc())
  @utf8.decode_lossy(self.bytes[start:end])
}

///|
/// A new binder only has to be fresh within the replaced expression.
/// Testing the source also covers free references to outer declarations.
fn AstCandidateVisitor::fresh_name(
  self : AstCandidateVisitor,
  expr : @syntax.Expr,
  stem : String,
) -> String {
  let original = self.expr_text(expr)
  let mut name = stem
  while original.contains(name) {
    name += "_"
  }
  name
}

///|
fn is_indexed_source(name : String) -> Bool {
  name
  is ("Array" | "ArrayView" | "FixedArray" | "ReadOnlyArray" | "MutArrayView")
}

///|
fn ungroup(expr : @syntax.Expr) -> @syntax.Expr {
  match expr {
    Group(expr~, ..) => ungroup(expr)
    _ => expr
  }
}
