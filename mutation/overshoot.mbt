///|
/// The exit is evaluated in its original scope after the extra visit. In
/// particular, a search still returns the first element that matched.
priv struct ShortCircuit {
  predicate : String
  item : String
  exit : @syntax.Expr
  other : @syntax.Expr?
}

///|
fn ungroup(expr : @syntax.Expr) -> @syntax.Expr {
  match expr {
    Group(expr~, ..) => ungroup(expr)
    _ => expr
  }
}

///|
fn is_exit(expr : @syntax.Expr) -> Bool {
  ungroup(expr) is (Break(label=None, ..) | Return(..))
}

///|
fn Callbacks::short_circuit(
  self : Callbacks,
  body : @syntax.Expr,
) -> ShortCircuit? {
  let (cond, exit, other) = match ungroup(body) {
    If(cond~, ifso~, ifnot~, ..) if is_exit(ifso) => (cond, ifso, ifnot)
    If(cond~, ifso~, ifnot=Some(stop), ..) if is_exit(stop) =>
      (cond, stop, Some(ifso))
    Guard(cond~, otherwise=Some(stop), body~, ..) if is_exit(stop) =>
      (cond, stop, Some(body))
    _ => return None
  }
  let call = match ungroup(cond) {
    Unary(op~, expr~, ..) if op.name is Ident(name="!") => ungroup(expr)
    expr => expr
  }
  guard self.call_inputs(call) is Some([item]) &&
    call is Apply(func=Ident(id~, ..), ..) &&
    id.name is Ident(name=predicate) &&
    self.params.get(predicate) is Some(Arrow(args~, res~, ..)) &&
    args.length() == 1 &&
    type_key(res) == Some("Bool") else {
    return None
  }
  Some({ predicate, item, exit: ungroup(exit), other, })
}

///|
fn ShortCircuit::lookahead(
  self : ShortCircuit,
  condition : String,
  result : String,
) -> String {
  "({ if \{condition} { let _ = \{self.predicate}(\{self.item}) }; \{result} })"
}

///|
/// For arrays and strings without an index, expose the loop's own cursor.
/// A second independent iterator would restart at the beginning. Splice
/// only AST-delimited ranges, preserving the original condition and exit.
fn AstCandidateVisitor::expose_iterator(
  self : AstCandidateVisitor,
  loop_ : @syntax.Expr,
  receiver : @syntax.Expr,
  stop : ShortCircuit,
) -> Unit {
  let original = self.expr_text(loop_)
  let mut cursor = "turtles_iter"
  while original.contains(cursor) {
    cursor += "_"
  }
  let (start, end) = @source.loc_bytes(self.boundaries, loop_.loc())
  let (src_start, src_end) = @source.loc_bytes(self.boundaries, receiver.loc())
  let (exit_start, exit_end) = @source.loc_bytes(
    self.boundaries,
    stop.exit.loc(),
  )
  guard start <= src_start && src_end <= exit_start && exit_end <= end else {
    return
  }
  let text = (i, j) => @utf8.decode_lossy(self.bytes[i:j])
  let extra = stop.lookahead(
    "\{cursor}.next() is Some(\{stop.item})",
    text(exit_start, exit_end),
  )
  let rewritten = text(start, src_start) +
    cursor +
    text(src_end, exit_start) +
    extra +
    text(exit_end, end)
  let collection = text(src_start, src_end)
  self.replace_expr(
    Overshoot,
    loop_,
    "({ let \{cursor} = \{collection}.iter(); \{rewritten} })",
  )
}

///|
fn Callbacks::foreach_overshoot(
  self : Callbacks,
  loop_ : @syntax.Expr,
  patterns : @list.List[@syntax.Pattern],
  source : @syntax.Expr,
  stop : ShortCircuit,
) -> Unit {
  guard source is Ident(id~, ..) &&
    id.name is Ident(name~) &&
    self.params.get(name) is Some(Name(constr_id~, ..)) &&
    constr_id.id is Ident(name=ty) else {
    return
  }
  let array = ty
    is ("Array" | "ArrayView" | "FixedArray" | "ReadOnlyArray" | "MutArrayView")
  let result = self.scanner.expr_text(stop.exit)
  match patterns.to_array() {
    [Var(x)] if x.name == stop.item =>
      if ty == "Iter" {
        let extra = stop.lookahead("\{name}.next() is Some(\{x.name})", result)
        self.scanner.replace_expr(Overshoot, stop.exit, extra)
      } else if array || ty is ("String" | "StringView") {
        self.scanner.expose_iterator(loop_, source, stop)
      }
    [Var(i), Var(x)] if array && x.name == stop.item => {
      let next = i.name + " + 1"
      let extra = "({ if \{next} < \{name}.length() { let _ = \{stop.predicate}(\{name}[\{next}]) }; \{result} })"
      self.scanner.replace_expr(Overshoot, stop.exit, extra)
    }
    _ => ()
  }
}

///|
/// Recognize a recursive spine by data flow. The first loop variable is
/// matched, its head is tested, and its tail feeds the same loop variable
/// on the continuing edge. No function or constructor name is assumed.
fn Callbacks::spine_overshoot(
  self : Callbacks,
  cursor : String,
  body : @syntax.Expr,
) -> Unit {
  guard ungroup(body) is Match(expr~, cases~, ..) else { return }
  let subject = match expr {
    Tuple(exprs~, ..) => exprs.head()
    _ => Some(expr)
  }
  guard subject is Some(Ident(id~, ..)) &&
    id.name is Ident(name~) &&
    name == cursor else {
    return
  }
  for arm in cases {
    let node = match arm.pattern {
      Tuple(pats~, ..) => pats.head()
      _ => Some(arm.pattern)
    }
    guard arm.guard_ is None &&
      node is Some(Constr(constr~, args=Some(args), ..)) &&
      constr.extra_info is NoExtraInfo &&
      args.to_array() is [head, tail] &&
      head.kind is Positional &&
      head.pat is Var(x) &&
      tail.pat is Var(xs) &&
      self.short_circuit(arm.body) is Some(stop) &&
      stop.item == x.name &&
      stop.other is Some(next) &&
      ungroup(next) is Continue(args=steps, label=None, ..) &&
      steps.head() is Some(Ident(id=rest, ..)) &&
      rest.name is Ident(name=tail_name) &&
      tail_name == xs.name else {
      continue
    }
    let probe = "\{tail_name} is \{constr.name.name}(\{stop.item}, ..)"
    self.scanner.replace_expr(
      Overshoot,
      stop.exit,
      stop.lookahead(probe, self.scanner.expr_text(stop.exit)),
    )
  }
}

///|
fn Callbacks::record_overshoot(self : Callbacks, expr : @syntax.Expr) -> Unit {
  match expr {
    ForEach(patterns~, expr=source, body~, label=None, ..) =>
      if self.short_circuit(body) is Some(stop) &&
        stop.other
        is (None | Some(Unit(faked=true, ..)) | Some(Continue(label=None, ..))) {
        self.foreach_overshoot(expr, patterns, source, stop)
      }
    For(binders~, body~, label=None, ..) if binders.head() is Some((first, _)) =>
      self.spine_overshoot(first.name, body)
    _ => ()
  }
}
