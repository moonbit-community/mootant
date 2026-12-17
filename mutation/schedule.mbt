///|
fn Callbacks::schedule_pair(
  self : Callbacks,
  pair : @syntax.Expr,
  left : @syntax.Expr,
  right : @syntax.Expr,
) -> Unit {
  guard left is Apply(func=Ident(id=f, ..), args=lhs, ..) &&
    right is Apply(func=Ident(id=g, ..), args=rhs, ..) &&
    f.name is Ident(name=a) &&
    g.name is Ident(name=b) &&
    a == b &&
    self.call_inputs(left) is Some(_) &&
    self.call_inputs(right) is Some(_) else {
    return
  }
  let arguments = (args : @list.List[@syntax.Argument]) => {
    args.to_array().map(arg => self.scanner.expr_text(arg.value))
  }
  guard arguments(lhs) != arguments(rhs) else { return }
  let tmp = self.scanner.fresh_name(pair, "turtles_right")
  let first = self.scanner.expr_text(left)
  let last = self.scanner.expr_text(right)
  self.scanner.replace_expr(
    Schedule,
    pair,
    "({ let \{tmp} = \{last}; (\{first}, \{tmp}) })",
  )
}

///|
/// Restrict writes to the slot belonging to this iteration. An append,
/// an accumulator or a read at another index can change the output order.
fn Callbacks::schedule_loop(self : Callbacks, loop_ : @syntax.Expr) -> Unit {
  guard loop_
    is ForEach(
      patterns~,
      expr=Ident(id~, ..),
      body~,
      init~,
      continue_block~,
      else_block=None,
      label=None,
      where_clause=None,
      ..
    ) &&
    init.is_empty() &&
    continue_block.is_empty() &&
    id.name is Ident(name=source) &&
    self.params.get(source) is Some(Name(constr_id~, ..)) &&
    constr_id.id is Ident(name=ty) &&
    is_indexed_source(ty) else {
    return
  }
  let (index, value) = match patterns.to_array() {
    [Var(x)] => (None, x.name)
    [Var(i), Var(x)] => (Some(i.name), x.name)
    _ => return
  }
  let body = ungroup(body)
  let call = match body {
    Apply(..) => body
    ArraySet(array=Ident(..), index=Ident(id~, ..), value~, ..) if id.name
      is Ident(name=i) &&
      index == Some(i) => value
    DotApply(self=Ident(..), method_name~, args~, return_self=false, ..) if method_name.name ==
      "unsafe_set" &&
      args.to_array() is [slot, arg] &&
      slot.value is Ident(id~, ..) &&
      id.name is Ident(name=i) &&
      index == Some(i) => arg.value
    _ => return
  }
  guard self.call_inputs(call) is Some(inputs) &&
    call is Apply(args~, ..) &&
    args.length() == inputs.length() else {
    return
  }
  match inputs {
    [x] if x == value => ()
    [i, x] if index == Some(i) && x == value => ()
    _ => return
  }
  let i = index.unwrap_or_else(() => {
    self.scanner.fresh_name(loop_, "turtles_index")
  })
  let action = self.scanner.expr_text(body)
  self.scanner.replace_expr(
    Schedule,
    loop_,
    "for \{i} = \{source}.length() - 1; \{i} >= 0; \{i} = \{i} - 1 { let \{value} = \{source}[\{i}]; \{action} }",
  )
}

///|
/// Only accept list builders whose callback references all supply the first
/// payload of a cons cell. Reject early returns that would bypass the final
/// reversal. The original builder determines forward vs reverse output.
priv struct MappedCells {
  callback : String
  mut references : Int32
  mut cells : Int32
  mut early_exit : Bool
}

///|
impl @syntax.IterVisitor for MappedCells with fn visit_Expr(self, expr) {
  match expr {
    Ident(id~, ..) if id.name is Ident(name~) && name == self.callback =>
      self.references += 1
    Return(..) | Function(..) | LetFn(..) | LetAnd(..) => self.early_exit = true
    Apply(func=Constr(..), args~, ..) if args.to_array() is [head, tail] &&
      head.kind is Positional &&
      tail.kind is Labelled(label) &&
      label.name == "tail" &&
      head.value is Apply(func=Ident(id~, ..), args=actuals, ..) &&
      id.name is Ident(name~) &&
      name == self.callback &&
      actuals.to_array() is [{ value: Ident(..), .. }] => self.cells += 1
    _ => ()
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}

///|
fn Callbacks::schedule_list(
  self : Callbacks,
  declared : Array[(String, @syntax.Type)],
  ret : @syntax.Type?,
  expr : @syntax.Expr,
) -> Unit {
  guard declared
    is [(xs, Name(constr_id~, ..)), (f, Arrow(args~, is_async=None, ..))] &&
    constr_id.id is Ident(name="List") &&
    args.length() == 1 &&
    ret is Some(Name(constr_id=target, ..)) &&
    target.id is Ident(name="List") &&
    self.params.contains(xs) &&
    self.params.contains(f) else {
    return
  }
  match expr {
    Match(expr=Ident(id~, ..), ..) if id.name is Ident(name~) && name == xs =>
      ()
    For(binders~, ..) if binders.any(p => {
        p.1 is Ident(id~, ..) && id.name is Ident(name~) && name == xs
      }) => ()
    _ => return
  }
  let found = MappedCells::{
    callback: f,
    references: 0,
    cells: 0,
    early_exit: false,
  }
  @syntax.IterVisitor::visit_Expr(found, expr)
  guard !found.early_exit && found.cells > 0 && found.references == found.cells else {
    return
  }
  let builder = self.scanner.expr_text(expr)
  self.scanner.replace_expr(
    Schedule,
    expr,
    "({ let \{xs} = \{xs}.rev(); \{builder} }).rev()",
  )
}

///|
fn Callbacks::record_schedule(self : Callbacks, expr : @syntax.Expr) -> Unit {
  match expr {
    Tuple(exprs~, ..) if exprs.to_array() is [a, b] =>
      self.schedule_pair(expr, a, b)
    ForEach(..) => self.schedule_loop(expr)
    _ => ()
  }
}
