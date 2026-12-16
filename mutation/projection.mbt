///|
/// A root must be a typed parameter. Drop a parameter if there is a local
/// binder with the same name anywhere in its body. Conservative, including
/// lambda arguments and match patterns, without inventing a name resolver.
priv struct BoundNames {
  names : Map[String, Unit]
}

///|
impl @syntax.IterVisitor for BoundNames with fn visit_Binder(self, binder) {
  self.names[binder.name] = ()
}

///|
priv struct Projections {
  scanner : AstCandidateVisitor
  params : Map[String, @syntax.Type]
}

///|
fn PackageTypes::fields(
  self : PackageTypes,
  ty : @syntax.Type,
) -> Array[(String, @syntax.Type)] {
  match ty {
    Tuple(tys~, ..) => tys.to_array().mapi((i, t) => (i.to_string(), t))
    Name(constr_id~, ..) => {
      guard constr_id.id is Ident(name~) &&
        self.declarations.get(name) is Some(Some(decl)) &&
        decl.components is Record(fields~, ..) else {
        return []
      }
      fields.to_array().map(f => (f.name.label, f.ty))
    }
    _ => []
  }
}

///|
fn accessor_name(accessor : @syntax.Accessor) -> String? {
  match accessor {
    Index(tuple_index~, ..) => Some(tuple_index.to_string())
    Label(label) => Some(label.name)
    Newtype(..) => None
  }
}

///|
fn field_type(
  fields : Array[(String, @syntax.Type)],
  name : String,
) -> @syntax.Type? {
  for (label, ty) in fields {
    if label == name {
      return Some(ty)
    }
  }
  None
}

///|
/// Never copy a receiver expression or change its evaluation count.
fn Projections::receiver(
  self : Projections,
  expr : @syntax.Expr,
) -> (String, @syntax.Type?)? {
  match expr {
    Ident(id~, ..) if id.name is Ident(name~) && self.params.contains(name) =>
      Some((name, self.params.get(name)))
    Field(record~, accessor~, ..) => {
      guard self.receiver(record) is Some((path, ty)) &&
        accessor_name(accessor) is Some(name) else {
        return None
      }
      let field = ty.bind(t => field_type(self.scanner.types.fields(t), name))
      Some((path + "." + name, field))
    }
    _ => None
  }
}

///|
/// Edit the selector alone. The parser can include the dot in a tuple
/// selector's span, so anchor at the checked end of the field expression.
fn Projections::select(
  self : Projections,
  expr : @syntax.Expr,
  name : String,
  other : String,
) -> Unit {
  if name == other {
    return
  }
  let finish = expr.loc().end
  let start = finish.cnum - name.char_length()
  guard start >= 0 else { return }
  let scanner = self.scanner
  guard @utf8.decode_lossy(
      scanner.bytes[scanner.boundaries[start]:scanner.boundaries[finish.cnum]],
    ) ==
    name else {
    return
  }
  scanner.record_range(
    Projection,
    other,
    start,
    finish.cnum,
    finish.lnum,
    finish.column() - name.char_length(),
  )
}

///|
fn Projections::read(self : Projections, expr : @syntax.Expr) -> Unit {
  guard expr is Field(record~, accessor~, ..) &&
    self.receiver(record) is Some((_, Some(ty))) &&
    accessor_name(accessor) is Some(name) else {
    return
  }
  let fields = self.scanner.types.fields(ty)
  guard field_type(fields, name).bind(type_key) is Some(key) else { return }
  for (sibling, other) in fields {
    if type_key(other) == Some(key) {
      self.select(expr, name, sibling)
    }
  }
}

///|
/// If the source type is imported, a function returning a declared record
/// still constrains each direct field initializer. Pair only reads from the
/// exact same receiver chain with identical destination types.
fn Projections::returned_record(
  self : Projections,
  expr : @syntax.Expr,
  ty : @syntax.Type,
) -> Unit {
  match expr {
    Let(body~, ..) | LetMut(body~, ..) | Guard(body~, ..) =>
      self.returned_record(body, ty)
    Sequence(last_expr~, ..) => self.returned_record(last_expr, ty)
    Group(expr~, ..) => self.returned_record(expr, ty)
    Record(fields~, ..) => {
      let shape = self.scanner.types.fields(ty)
      if shape.is_empty() {
        return
      }
      let reads = fields
        .to_array()
        .filter_map(f => {
          guard f.expr is Field(record~, accessor~, ..) &&
            self.receiver(record) is Some((path, _)) &&
            accessor_name(accessor) is Some(name) &&
            field_type(shape, f.label.name).bind(type_key) is Some(key) else {
            return None
          }
          Some((f.expr, path, name, key))
        })
      for (site, path, name, key) in reads {
        for (_, peer, other, kind) in reads {
          if path == peer && key == kind {
            self.select(site, name, other)
          }
        }
      }
    }
    _ => ()
  }
}

///|
/// Replace one ordinary argument with a same-typed peer already present
/// in this call. Label puns and effectful argument expressions stay intact.
fn Projections::arguments(
  self : Projections,
  args : @list.List[@syntax.Argument],
) -> Unit {
  let peers = args
    .to_array()
    .filter_map(arg => {
      guard arg.kind is (Positional | Labelled(_)) &&
        arg.value is Ident(id~, ..) &&
        id.name is Ident(name~) &&
        self.params.get(name).bind(type_key) is Some(key) else {
        return None
      }
      Some((arg.value, name, key))
    })
  for (site, name, key) in peers {
    for (_, other, kind) in peers {
      if key == kind && name != other {
        self.scanner.replace_expr(Projection, site, other)
      }
    }
  }
}

///|
impl @syntax.IterVisitor for Projections with fn visit_Expr(self, expr) {
  match expr {
    Field(..) => self.read(expr)
    Apply(args~, ..) | DotApply(args~, ..) => self.arguments(args)
    Mutate(field~, ..) => {
      @syntax.IterVisitor::visit_Expr(self, field)
      return
    }
    ArraySet(index~, value~, ..) | ArrayAugmentedSet(index~, value~, ..) => {
      @syntax.IterVisitor::visit_Expr(self, index)
      @syntax.IterVisitor::visit_Expr(self, value)
      return
    }
    _ => ()
  }
  @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
}

///|
fn AstCandidateVisitor::record_projections(
  self : AstCandidateVisitor,
  params : @list.List[@syntax.Parameter],
  ret : @syntax.Type?,
  body : @syntax.DeclBody,
) -> Unit {
  guard (self.enabled)(Projection) && body is DeclBody(expr~) else { return }
  let bindings = BoundNames::{ names: Map([]), }
  @syntax.IterVisitor::visit_Expr(bindings, expr)
  let parameters = Map([])
  for (name, ty) in declared_parameters(params) {
    if !bindings.names.contains(name) {
      parameters[name] = ty
    }
  }
  if parameters.is_empty() {
    return
  }
  let visitor = Projections::{ scanner: self, params: parameters, }
  if ret is Some(ty) {
    visitor.returned_record(expr, ty)
  }
  @syntax.IterVisitor::visit_Expr(visitor, expr)
}
