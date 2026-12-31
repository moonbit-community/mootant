///|
/// Translate declared types into the closed shapes understood by the
/// generator. Do not infer constructors, fields or types from probe output.
fn probe_scalar(pkg : PkgIndex, ty : @syntax.Type) -> @synthesis.Scalar? {
  guard ty is Name(constr_id~, tys~, ..) &&
    tys.is_empty() &&
    constr_id.id is Ident(name~) &&
    !pkg.declarations.contains(name) else {
    return None
  }
  @synthesis.scalar(name)
}

///|
fn probe_shape(pkg : PkgIndex, ty : @syntax.Type) -> @synthesis.Shape? {
  let scalar = t => probe_scalar(pkg, t)
  match ty {
    Option(ty~, ..) => scalar(ty).map(t => @synthesis.Shape::Optional(t))
    Tuple(tys~, ..) => {
      guard tys.to_array() is [first, second] &&
        scalar(first) is Some(a) &&
        scalar(second) is Some(b) else {
        return None
      }
      Some(Pair(a, b))
    }
    Arrow(args~, res~, is_async=None, ..) => {
      guard scalar(res) is Some(result) else { return None }
      match args.to_array() {
        [] => Some(Thunk(result))
        [arg] if scalar(arg) is Some(input) => Some(Mapping(input, result))
        _ => None
      }
    }
    Name(constr_id~, tys~, ..) if constr_id.id is Ident(name~) => {
      if pkg.declarations.contains(name) {
        guard tys.is_empty() &&
          pkg.declarations[name] is Some(decl) &&
          decl.params.is_empty() else {
          return None
        }
        return probe_declaration(pkg, decl)
      }
      match (name, tys.to_array()) {
        (_, []) if scalar(ty) is Some(t) => Some(Atom(t))
        ("Array", [a]) if scalar(a) is Some(t) => Some(Sequence(t))
        ("Iter", [a]) if scalar(a) is Some(t) => Some(Stream(t))
        ("Option", [a]) if scalar(a) is Some(t) => Some(Optional(t))
        ("Result", [a, b]) if scalar(a) is Some(ok) && scalar(b) is Some(err) =>
          Some(Either(ok, err))
        _ => None
      }
    }
    _ => None
  }
}

///|
fn probe_declaration(
  pkg : PkgIndex,
  decl : @syntax.TypeDecl,
) -> @synthesis.Shape? {
  match decl.components {
    Record(fields~, ..) => {
      let names = []
      for field in fields {
        guard !field.mut_ &&
          !field.attrs.any(a => a.raw.has_prefix("#cfg")) &&
          probe_scalar(pkg, field.ty) is Some(ty) else {
          return None
        }
        names.push((field.name.label, ty))
      }
      Some(Record(names))
    }
    Variant(tags) => {
      let names = []
      for tag in tags {
        guard !tag.attrs.any(a => a.raw.has_prefix("#cfg")) else { return None }
        if tag.args is Some(args) {
          guard args.to_array() is [arg] &&
            arg.label is None &&
            !arg.mut_ &&
            probe_scalar(pkg, arg.ty) is Some(_) else {
            return None
          }
        }
        names.push((tag.name.name, tag.args is Some(_)))
      }
      Some(Tags(names))
    }
    _ => None
  }
}

///|
/// Recognize only complete, closed expressions over a supplied value.
/// Other calls and writes anywhere in the expression still disqualify it.
fn closed_sample(
  expr : @syntax.Expr,
  name : String,
  array~ : Bool,
  allow_fail~ : Bool,
) -> Bool {
  let read = e => closed_sample(e, name, array~, allow_fail~)
  match expr {
    Constant(..) => true
    Ident(id~, ..) => id.name is Ident(name=x) && x == name
    ArrayGet(array=xs, index~, ..) => array && read(xs) && read(index)
    If(cond~, ifso~, ifnot=Some(other), ..) =>
      read(cond) && read(ifso) && read(other)
    DotApply(self=Ident(id~, ..), method_name~, args~, return_self=false, ..) =>
      array &&
      id.name is Ident(name=x) &&
      x == name &&
      args.is_empty() &&
      method_name.name is ("is_empty" | "length")
    Constr(constr~, ..) =>
      constr.extra_info is NoExtraInfo && constr.name.name == "None"
    Apply(func=Ident(id~, ..), args~, ..) =>
      allow_fail &&
      id.name is Ident(name="fail") &&
      args.to_array() is [arg] &&
      arg.value is Constant(c=String(_), ..)
    Apply(func=Constr(constr~, ..), args~, ..) =>
      constr.extra_info is NoExtraInfo &&
      constr.name.name == "Some" &&
      args.to_array() is [arg] &&
      read(arg.value)
    _ => false
  }
}

///|
/// A locally constructed core Lazy captures exactly the supplied thunk.
/// Forcing any other receiver or running extra statements is not modelled.
fn delayed_sample(expr : @syntax.Expr, input : String, pkg : PkgIndex) -> Bool {
  guard expr
    is Let(
      pattern=Var(cell),
      expr=Apply(func=Constr(constr~, ..), args~, ..),
      body=Function(func~, ..),
      ..
    ) &&
    constr.extra_info is Package(alias_) &&
    constr.name.name == "Lazy" &&
    pkg.imports.get(alias_) == Some("moonbitlang/core/lazy") &&
    args.to_array() is [arg] &&
    arg.value is Ident(id~, ..) &&
    id.name is Ident(name=x) &&
    x == input &&
    func.parameters.is_empty() &&
    func.is_async is None else {
    return false
  }
  func.body
  is DotApply(
    self=Ident(id=receiver, ..),
    method_name~,
    args=forces,
    return_self=false,
    ..
  ) &&
  receiver.name is Ident(name=y) &&
  y == cell.name &&
  method_name.name == "force" &&
  forces.is_empty()
}

///|
fn synthesis_skip(index : ModuleIndex, entry : FnInfo) -> WitnessSkip? {
  if entry.cfg {
    return Some(Cfg)
  }
  if entry.is_async || entry.generic || entry.stub || !entry.params_ok {
    return Some(EffectsUnknown)
  }
  let skip = call_graph_skip(index, entry)
  guard skip is Some(EffectsUnknown) &&
    entry.edges.is_empty() &&
    entry.params is [input] &&
    entry.body is DeclBody(expr~) else {
    return skip
  }
  let pkg = index.pkgs[entry.pkg]
  match probe_shape(pkg, input.ty) {
    Some(Sequence(_) | Atom(_)) as shape if closed_sample(
        expr,
        input.name,
        array=shape is Some(Sequence(_)),
        allow_fail=entry.raises &&
          !pkg.symbols.contains("fail") &&
          input.name != "fail",
      ) => None
    Some(Thunk(_)) if delayed_sample(expr, input.name, pkg) => None
    _ => skip
  }
}
