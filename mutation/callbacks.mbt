///|
/// Drop a parameter if any local binder could shadow it. Keep the same
/// conservative evidence for projections and calls through a parameter.
priv struct BoundNames {
  names : Map[String, Unit]
  mutable : Map[String, Unit]
}

///|
impl @syntax.IterVisitor for BoundNames with fn visit_Binder(self, binder) {
  self.names[binder.name] = ()
}

///|
impl @syntax.IterVisitor for BoundNames with fn visit_Expr(self, expr) {
  if expr is LetMut(binder~, ..) {
    self.mutable[binder.name] = ()
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}

///|
fn bound_names(expr : @syntax.Expr) -> BoundNames {
  let bindings = BoundNames::{ names: Map([]), mutable: Map([]), }
  @syntax.IterVisitor::visit_Expr(bindings, expr)
  bindings
}

///|
priv struct Callbacks {
  scanner : AstCandidateVisitor
  params : Map[String, @syntax.Type]
  locals : BoundNames
}

///|
fn AstCandidateVisitor::record_parameter_edits(
  self : AstCandidateVisitor,
  params : @list.List[@syntax.Parameter],
  ret : @syntax.Type?,
  body : @syntax.DeclBody,
) -> Unit {
  let calls = (self.enabled)(Unshare) ||
    (self.enabled)(Callback) ||
    (self.enabled)(Overshoot) ||
    (self.enabled)(Schedule)
  guard body is DeclBody(expr~) else { return }
  let force = (self.enabled)(Force)
  let representative = (self.enabled)(Representative)
  let needs_scope = force || representative || (self.enabled)(Projection)
  guard calls || needs_scope else { return }
  let declared = declared_parameters(params)
  let is_callback = ty => ty is @syntax.Type::Arrow(is_async=None, ..)
  let scan_calls = calls && declared.any(p => is_callback(p.1))
  guard scan_calls || needs_scope else { return }
  let locals = bound_names(expr)
  let parameters = Map([])
  for (name, ty) in declared {
    if !locals.names.contains(name) {
      parameters[name] = ty
    }
  }
  if force {
    self.record_forces(expr, parameters, locals)
  }
  if representative {
    let keys = Representatives::{ scanner: self, params: parameters, }
    @syntax.IterVisitor::visit_Expr(keys, expr)
  }
  guard !parameters.is_empty() else { return }
  if (self.enabled)(Projection) {
    self.record_projections(parameters, ret, expr)
  }
  if scan_calls {
    let visitor = Callbacks::{ scanner: self, params: parameters, locals, }
    if (self.enabled)(Schedule) && params.length() == 2 {
      visitor.schedule_list(declared, ret, expr)
    }
    @syntax.IterVisitor::visit_Expr(visitor, expr)
  }
}

///|
/// Evidence for a complete call, including thunks. Never replay the
/// computation of an argument or assume a method or global is a callback.
fn Callbacks::call_inputs(
  self : Callbacks,
  expr : @syntax.Expr,
) -> Array[String]? {
  guard expr is Apply(func=Ident(id~, ..), args~, ..) &&
    id.name is Ident(name~) &&
    self.params.get(name) is Some(Arrow(args=types, is_async=None, ..)) &&
    args.length() == types.length() else {
    return None
  }
  let inputs = []
  for arg in args {
    guard arg.kind is Positional else { return None }
    match arg.value {
      Ident(id~, ..) if id.name is Ident(name=x) &&
        (self.params.contains(x) || self.locals.names.contains(x)) &&
        !self.locals.mutable.contains(x) => inputs.push(x)
      Constant(..) | Unit(..) => ()
      _ => return None
    }
  }
  Some(inputs)
}

///|
impl @syntax.IterVisitor for Callbacks with fn visit_Expr(self, expr) {
  if (self.scanner.enabled)(Unshare) &&
    expr is Let(pattern~, expr=init, body~, ..) &&
    pattern is (Var(binder) | Constraint(pat=Var(binder), ..)) &&
    self.call_inputs(init) is Some(inputs) {
    self.record_unshare(binder.name, init, inputs, body)
  }
  if (self.scanner.enabled)(Callback) &&
    expr is Apply(..) &&
    self.call_inputs(expr) is Some(_) {
    let call = self.scanner.expr_text(expr)
    self.scanner.replace_expr(Callback, expr, "({ let _ = \{call}; \{call} })")
  }
  if (self.scanner.enabled)(Overshoot) {
    self.record_overshoot(expr)
  }
  if (self.scanner.enabled)(Schedule) {
    self.record_schedule(expr)
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}
