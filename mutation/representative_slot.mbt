///|
fn some_binding(pat : @syntax.Pattern) -> @syntax.Pattern? {
  guard pat is Constr(constr~, args=Some(args), ..) &&
    constr.name.name == "Some" &&
    args.to_array() is [arg] else {
    return None
  }
  Some(arg.pat)
}

///|
fn pair_key(expr : @syntax.Expr) -> @syntax.Expr? {
  guard expr is Tuple(exprs~, ..) && exprs.to_array() is [key, _] else {
    return None
  }
  Some(key)
}

///|
fn slot_lookup(expr : @syntax.Expr) -> (@syntax.Expr, String)? {
  guard expr
    is DotApply(self=receiver, method_name~, args~, return_self=false, ..) &&
    method_name.name == "get" &&
    receiver is (Ident(..) | Field(record=Ident(..), ..)) &&
    args.to_array() is [{ kind: Positional, value, }] &&
    simple_id(value) is Some(key) else {
    return None
  }
  Some((receiver, key))
}

///|
fn Representatives::stored_key(
  self : Representatives,
  expr : @syntax.Expr,
  slot : String,
  old : String,
  source : String,
) -> @syntax.Expr? {
  guard expr
    is DotApply(self=receiver, method_name~, args~, return_self=false, ..) &&
    method_name.name == "set" &&
    self.scanner.expr_text(receiver) == source &&
    args.to_array() is [index, item] &&
    simple_id(index.value) == Some(slot) &&
    item.value is Apply(func=Constr(constr~, ..), args=payload, ..) &&
    constr.name.name == "Some" &&
    payload.to_array() is [entry] &&
    pair_key(entry.value) is Some(site) &&
    simple_id(site) == Some(old) else {
    return None
  }
  Some(site)
}

///|
/// A successful get alone does not show that the stored pair holds that
/// key. Require the missing-key path to append it to the same backing store.
priv struct InsertedKeys {
  scanner : AstCandidateVisitor
  key : String
  stores : Map[String, Unit]
}

///|
impl @syntax.IterVisitor for InsertedKeys with fn visit_Expr(self, expr) {
  if expr is DotApply(self=receiver, method_name~, args~, ..) &&
    receiver is (Ident(..) | Field(record=Ident(..), ..)) &&
    method_name.name == "push" &&
    args.to_array() is [arg] {
    let pair = match arg.value {
      Apply(func=Constr(constr~, ..), args=payload, ..) if constr.name.name ==
        "Some" &&
        payload.to_array() is [entry] => entry.value
      value => value
    }
    if pair_key(pair).bind(simple_id) == Some(self.key) {
      self.stores[self.scanner.expr_text(receiver)] = ()
    }
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}

///|
fn Representatives::slot_updates(
  self : Representatives,
  lookup : @syntax.Expr,
  cases : @list.List[@syntax.Case],
) -> Unit {
  guard slot_lookup(lookup) is Some((_, key)) &&
    cases.find(c => {
      c.guard_ is None &&
      c.pattern is Constr(constr~, args=None, ..) &&
      constr.name.name == "None"
    })
    is Some(missing) &&
    !bound_names(missing.body).names.contains(key) else {
    return
  }
  let inserted = InsertedKeys::{ scanner: self.scanner, key, stores: Map([]), }
  @syntax.IterVisitor::visit_Expr(inserted, missing.body)
  guard !inserted.stores.is_empty() else { return }
  for arm in cases {
    guard arm.guard_ is None &&
      some_binding(arm.pattern) is Some(Var(index)) &&
      key != index.name else {
      continue
    }
    let slot = index.name
    match ungroup(arm.body) {
      ArraySet(array~, index=at, value~, ..) if simple_id(at) == Some(slot) &&
        simple_id(array) is Some(name) &&
        inserted.stores.contains(name) &&
        pair_key(value) is Some(site) &&
        run_read(site) is Some((other, read, true)) &&
        name == other &&
        simple_id(read) == Some(slot) =>
        self.scanner.replace_expr(Representative, site, key)
      Guard(cond=Is(expr=get, pat~, ..), body=Record(fields~, ..), ..) if slot_lookup(
          get,
        )
        is Some((source, at)) &&
        at == slot &&
        inserted.stores.contains(self.scanner.expr_text(source)) &&
        some_binding(pat).bind(some_binding) is Some(Tuple(pats~, ..)) &&
        pats.to_array() is [Var(old), Any(..)] &&
        old.name != key &&
        old.name != slot =>
        for field in fields {
          if self.stored_key(
              field.expr,
              slot,
              old.name,
              self.scanner.expr_text(source),
            )
            is Some(site) {
            self.scanner.replace_expr(
              Representative,
              site,
              "({ let _ = \{old.name}; \{key} })",
            )
          }
        }
      _ => ()
    }
  }
}
