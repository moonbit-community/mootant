///|
/// Evidence for which two keys can represent the same entry is local to
/// one equality arm, one contiguous run, or one successful slot lookup.
priv struct Representatives {
  scanner : AstCandidateVisitor
  params : Map[String, @syntax.Type]
}

///|
fn simple_id(expr : @syntax.Expr) -> String? {
  guard expr is Ident(id~, ..) && id.name is Ident(name~) else { return None }
  Some(name)
}

///|
fn equality_operands(expr : @syntax.Expr) -> (@syntax.Expr, @syntax.Expr)? {
  guard ungroup(expr) is Infix(op~, lhs~, rhs~, ..) &&
    op.name is Ident(name="==") else {
    return None
  }
  Some((lhs, rhs))
}

///|
fn compared_keys(expr : @syntax.Expr) -> (@syntax.Expr, @syntax.Expr)? {
  guard expr
    is DotApply(self=receiver, method_name~, args~, return_self=false, ..) &&
    method_name.name == "compare" &&
    args.to_array() is [{ value, kind: Positional, }] else {
    return None
  }
  Some((receiver, value))
}

///|
fn zero_comparison(cond : @syntax.Expr) -> @syntax.Expr? {
  match equality_operands(cond) {
    Some((expr, Constant(c=Int("0"), ..)))
    | Some((Constant(c=Int("0"), ..), expr)) => Some(expr)
    _ => None
  }
}

///|
/// Skip scalar keys whose equal values cannot carry distinct labels.
fn representative_type(ty : @syntax.Type) -> String? {
  match type_key(ty) {
    Some(
      "Bool"
      | "Byte"
      | "Char"
      | "Int16"
      | "Int32"
      | "Int64"
      | "UInt16"
      | "UInt32"
      | "UInt64"
      | "String"
      | "Unit",
    ) => None
    ty => ty
  }
}

///|
/// Only replace a returned representative or the key position of a
/// reconstructed entry. Never rewrite a comparison or a payload use.
fn returned_key(expr : @syntax.Expr) -> @syntax.Expr? {
  match ungroup(expr) {
    Return(return_value=Some(value), ..) | Break(arg=Some(value), ..) =>
      returned_key(value)
    Tuple(exprs~, ..) => exprs.head()
    Apply(func=Constr(constr~, ..), args~, ..) if constr.name.name == "Some" &&
      args.to_array() is [{ value, kind: Positional, }] => returned_key(value)
    Apply(func=Constr(..), args~, ..) | Apply(func=Ident(..), args~, ..) if args.length() >
      1 &&
      args.head() is Some({ value, kind: Positional, }) => Some(value)
    Ident(..) as id => Some(id)
    _ => None
  }
}

///|
fn Representatives::equal_branch(
  self : Representatives,
  pair : (@syntax.Expr, @syntax.Expr),
  branch : @syntax.Expr,
  direct_eq~ : Bool,
) -> Unit {
  guard simple_id(pair.0) is Some(a) &&
    simple_id(pair.1) is Some(b) &&
    a != b &&
    returned_key(branch) is Some(site) &&
    simple_id(site) is Some(kept) &&
    (kept == a || kept == b) else {
    return
  }
  // For == require the same declared key type. compare also occurs
  // between an incoming parameter and the stored key of a tree pattern.
  match (self.params.get(a), self.params.get(b)) {
    (Some(lhs), Some(rhs)) if representative_type(lhs) is Some(ty) &&
      representative_type(rhs) == Some(ty) => ()
    (Some(ty), None) | (None, Some(ty)) if !direct_eq &&
      representative_type(ty) is Some(_) => ()
    _ => return
  }
  self.scanner.replace_expr(Representative, site, if kept == a { b } else { a })
}

///|
impl @syntax.IterVisitor for Representatives with fn visit_Expr(self, expr) {
  match expr {
    If(cond~, ifso~, ..) =>
      if zero_comparison(cond).bind(compared_keys) is Some(pair) {
        self.equal_branch(pair, ifso, direct_eq=false)
      } else if equality_operands(cond) is Some(pair) {
        self.equal_branch(pair, ifso, direct_eq=true)
      }
    Let(pattern=Var(result), expr=init, body~, ..) =>
      if init is For(..) {
        self.ordered_run(result.name, init, body)
      } else if compared_keys(init) is Some(pair) &&
        body is If(cond~, ifso~, ..) &&
        zero_comparison(cond).bind(simple_id) == Some(result.name) &&
        simple_id(pair.0) != Some(result.name) &&
        simple_id(pair.1) != Some(result.name) {
        self.equal_branch(pair, ifso, direct_eq=false)
      }
    Match(expr=lookup, cases~, ..) => self.slot_updates(lookup, cases)
    _ => ()
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}
