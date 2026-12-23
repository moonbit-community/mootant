///|
/// Demands are collected in source order. Each enclosing boundary examines
/// just the suffix visited beneath it, including nested delayed tails.
priv struct Demands {
  scanner : AstCandidateVisitor
  params : Map[String, @syntax.Type]
  locals : BoundNames
  sites : Array[(String, @syntax.Expr)]
}

///|
fn AstCandidateVisitor::record_forces(
  self : AstCandidateVisitor,
  expr : @syntax.Expr,
  params : Map[String, @syntax.Type],
  locals : BoundNames,
) -> Unit {
  let visitor = Demands::{ scanner: self, params, locals, sites: [], }
  @syntax.IterVisitor::visit_Expr(visitor, expr)
}

///|
/// Move one force out of the thunk and refer to its value at the old site.
/// A second force at the capture point would repeat non-memoized work.
fn AstCandidateVisitor::hoist_force(
  self : AstCandidateVisitor,
  thunk : @syntax.Expr,
  demand : @syntax.Expr,
) -> Unit {
  let (start, end) = @source.loc_bytes(self.boundaries, thunk.loc())
  let (call_start, call_end) = @source.loc_bytes(self.boundaries, demand.loc())
  guard start <= call_start && call_end <= end else { return }
  let name = self.fresh_name(thunk, "mootant_forced")
  let before = @utf8.decode_lossy(self.bytes[start:call_start])
  let after = @utf8.decode_lossy(self.bytes[call_end:end])
  let call = self.expr_text(demand)
  self.replace_expr(
    Force,
    thunk,
    "({ let \{name} = \{call}; \{before}\{name}\{after} })",
  )
}

///|
fn contains_site(outer : @syntax.Expr, inner : @syntax.Expr) -> Bool {
  outer.loc().start.cnum <= inner.loc().start.cnum &&
  inner.loc().end.cnum <= outer.loc().end.cnum
}

///|
/// If the condition, a guard, or both arms demand the cell, there is no
/// undemanded alternative. Never move a match binder into a sibling arm.
fn Demands::alternative(
  self : Demands,
  boundary : @syntax.Expr,
  left : @syntax.Expr,
  right : @syntax.Expr,
  first : Int32,
) -> Unit {
  let bound = bound_names(boundary)
  let seen = Map([])
  for i in first..<self.sites.length() {
    let (name, site) = self.sites[i]
    guard !bound.names.contains(name) && !seen.contains(name) else { continue }
    seen[name] = ()
    let (active, idle) = if contains_site(left, site) {
      (left, right)
    } else if contains_site(right, site) {
      (right, left)
    } else {
      continue
    }
    guard self.sites[first:].all(s => s.0 != name || contains_site(active, s.1)) else {
      continue
    }
    let target = ungroup(idle)
    guard target.loc().start.cnum < target.loc().end.cnum else { continue }
    let original = self.scanner.expr_text(target)
    // An 'else if' is a direct conditional, so replacing the inner
    // conditional needs a block after 'else', not a parenthesized value.
    let block = "{ let _ = \{self.scanner.expr_text(site)}; \{original} }"
    let replacement = if idle is (If(..) | Unit(faked=true, ..)) {
      block
    } else {
      "(\{block})"
    }
    self.scanner.replace_expr(Force, target, replacement)
  }
}

///|
impl @syntax.IterVisitor for Demands with fn visit_Expr(self, expr) {
  let first = self.sites.length()
  if expr
    is DotApply(self=Ident(id~, ..), method_name~, args~, return_self=false, ..) &&
    method_name.name == "force" &&
    args.is_empty() &&
    id.name is Ident(name~) &&
    (self.params.contains(name) || self.locals.names.contains(name)) &&
    !self.locals.mutable.contains(name) {
    self.sites.push((name, expr))
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
  guard self.sites.length() > first else { return }
  match expr {
    Function(func~, ..) if func.parameters.is_empty() &&
      func.is_async is None &&
      func.error_type is NoErrorType => {
      let bound = bound_names(expr)
      let seen = Map([])
      for i in first..<self.sites.length() {
        let (name, site) = self.sites[i]
        guard !bound.names.contains(name) && !seen.contains(name) else {
          continue
        }
        seen[name] = ()
        self.scanner.hoist_force(expr, site)
      }
    }
    If(ifso~, ifnot=Some(other), ..) =>
      self.alternative(expr, ifso, other, first)
    Match(cases~, ..) if cases.to_array() is [a, b] &&
      a.guard_ is None &&
      b.guard_ is None => self.alternative(expr, a.body, b.body, first)
    Function(..) | LetFn(..) | LetAnd(..) | Try(..) | TryOperator(..) =>
      self.sites.truncate(first)
    _ => ()
  }
}
