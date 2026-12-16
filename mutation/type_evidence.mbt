///|
/// Source-level declarations for one package. Duplicate type names may
/// describe different targets and cannot safely resolve a projection.
struct PackageTypes {
  declarations : Map[String, @syntax.TypeDecl?]
}

///|
fn PackageTypes::add(self : PackageTypes, impls : Array[@syntax.Impl]) -> Unit {
  for item in impls {
    guard item is TopTypeDef(decl) else { continue }
    self.declarations[decl.tycon] = if self.declarations.contains(decl.tycon) ||
      decl.attrs.any(attr => attr.raw.has_prefix("#cfg")) {
      None
    } else {
      Some(decl)
    }
  }
}

///|
/// Index the package's source files, including declarations outside a user's
/// file filter. Malformed files supply no evidence. Scanning a malformed
/// file itself still raises a diagnostic.
pub fn package_types(files : Array[(String, String)]) -> PackageTypes {
  let types = PackageTypes::{ declarations: Map([]), }
  for (path, text) in files {
    let parsed = @source.parse(path, text) catch { _ => continue }
    types.add(parsed.impls)
  }
  types
}

///|
/// Canonical spelling for known annotations. Location and formatting do not
/// participate. Preserve qualification and all type arguments. Never equate
/// two missing annotations or guess alias expansion.
fn type_key(ty : @syntax.Type) -> String? {
  match ty {
    Name(constr_id~, tys~, ..) => {
      let base = match constr_id.id {
        Ident(name="Int") => "Int32"
        Ident(name="UInt") => "UInt32"
        Ident(name~) => name
        Dot(pkg~, id~) => "@\{pkg}.\{id}"
      }
      if tys.is_empty() {
        return Some(base)
      }
      let args = []
      for arg in tys {
        guard type_key(arg) is Some(key) else { return None }
        args.push(key)
      }
      Some(base + "[" + args.join(",") + "]")
    }
    Option(ty~, ..) => type_key(ty).map(key => "Option[" + key + "]")
    Tuple(tys~, ..) => {
      let args = []
      for item in tys {
        guard type_key(item) is Some(key) else { return None }
        args.push(key)
      }
      Some("(" + args.join(",") + ")")
    }
    _ => None
  }
}

///|
fn declared_parameters(
  params : @list.List[@syntax.Parameter],
) -> Array[(String, @syntax.Type)] {
  params
  .to_array()
  .filter_map(param => {
    match param {
      Positional(binder~, ty=Some(ty)) | Labelled(binder~, ty=Some(ty)) =>
        Some((binder.name, ty))
      _ => None
    }
  })
}

///|
fn AstCandidateVisitor::replace_expr(
  self : AstCandidateVisitor,
  group : OperatorGroup,
  expr : @syntax.Expr,
  replacement : String,
) -> Unit {
  let loc = expr.loc()
  self.record_range(
    group,
    replacement,
    loc.start.cnum,
    loc.end.cnum,
    loc.start.lnum,
    loc.start.column(),
  )
}
