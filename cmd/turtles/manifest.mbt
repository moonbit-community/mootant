///|
/// Read `name = "..."` out of a moon.mod / moon.mod.json manifest — the
/// module identity import paths are checked against.
async fn module_name_of(root : String) -> String? {
  let toml = path_join(root, "moon.mod")
  if @fs.exists(toml) {
    let text = @fs.read_file(toml).text() catch { _ => return None }
    for line in text.split("\n") {
      let line = line.trim().to_owned()
      if line.has_prefix("name") {
        match line.find("\"") {
          Some(first) =>
            match line.rev_find("\"") {
              Some(last) if last > first =>
                return Some(line[first + 1:last].to_owned())
              _ => ()
            }
          None => ()
        }
      }
    }
    return None
  }
  let json_manifest = path_join(root, "moon.mod.json")
  if @fs.exists(json_manifest) {
    let text = @fs.read_file(json_manifest).text() catch { _ => return None }
    let json = @json.parse(text) catch { _ => return None }
    guard json is Object(fields) else { return None }
    return json_field_string(fields, "name")
  }
  None
}

///|
/// Directories holding a package manifest, relative to the module root —
/// `"."` for the module root itself. Used to map a source file to its
/// owning package dir.
async fn collect_pkg_dirs(root : String) -> Map[String, Bool] {
  let dirs : Map[String, Bool] = Map([])
  let stack : Array[String] = ["."]
  while stack.length() > 0 {
    let dir = match stack.pop() {
      Some(dir) => dir
      None => break
    }
    let abs = if dir == "." { root } else { path_join(root, dir) }
    if @fs.exists(path_join(abs, "moon.pkg")) ||
      @fs.exists(path_join(abs, "moon.pkg.json")) {
      dirs[dir] = true
    }
    for name in @fs.readdir(abs, include_hidden=true, sort=false) {
      let full = path_join(abs, name)
      let kind = @fs.kind(full) catch { _ => continue }
      guard kind is Directory else { continue }
      if should_skip_dir(name) {
        continue
      }
      if is_nested_module(full) {
        continue
      }
      stack.push(if dir == "." { name } else { dir + "/" + name })
    }
  }
  dirs
}

///|
/// Owning package dir of a module-relative source path — the deepest
/// manifest dir containing it.
fn pkg_dir_of(pkg_dirs : Map[String, Bool], path : String) -> String {
  // Analysis can index loose files under ".". A test plan with unknown
  // ownership instead requests the module-wide test scope.
  containing_package(pkg_dirs, path).unwrap_or(".")
}

///|
/// Use Moon's manifest parser for import paths, aliases and scopes.
/// This keeps comments and whitespace from masquerading as imports.
/// Malformed manifests and conflicting aliases grant no analysis permissions.
fn pkg_text_import_entries(
  text : String,
  scope : String,
) -> Array[(String, String?)] {
  pkg_text_import_resolution(text, scope).unwrap_or([])
}

///|
/// None means unresolved; Some([]) means a successfully resolved empty scope.
/// Only the latter can safely receive an implicit self alias.
fn pkg_text_import_resolution(
  text : String,
  scope : String,
) -> Array[(String, String?)]? {
  let result = @moon_config.parse_moon_pkg(text)
  // Unrelated deprecation warnings do not invalidate resolved import identities.
  if !result.diagnostics.errors.is_empty() {
    return None
  }
  pkg_ast_import_resolution(result.ast.0.iter().collect(), scope)
}

///|
/// Resolve an already validated statement set. Purity callers always supply
/// every statement, so visible conditional imports still fail closed.
fn pkg_ast_import_resolution(
  statements : Array[@moon_config.Statement],
  scope : String,
) -> Array[(String, String?)]? {
  // Legacy fields select package paths, but retained modern alias metadata
  // still applies. Collect both representations before resolving identities.
  let legacy : Map[String, Array[(String, String?)]] = Map([])
  for statement in statements {
    let fields = match statement {
      @moon_config.Statement::Assign(field) => [field]
      @moon_config.Statement::Expr(
        @moon_config.Expr::Apply(name="options", args~, ..),
      ) => args
      _ => []
    }
    for field in fields {
      let key = match field.key {
        "import" => "source"
        "test-import" => "test"
        "wbtest-import" => "wbtest"
        _ => continue
      }
      if key != "source" && key != scope {
        continue
      }
      if legacy.contains(key) {
        return None
      }
      guard pkg_legacy_import_entries(field.value) is Some(imports) else {
        return None
      }
      legacy[key] = imports
    }
  }
  let blocks : Array[(String, Array[(String, String?)])] = []
  for statement in statements {
    if statement
      is @moon_config.Statement::Import(items~, kind~, conditions~, ..) {
      let key = match kind {
        Normal => "source"
        Test => "test"
        Wbtest => "wbtest"
      }
      if key != "source" && key != scope {
        continue
      }
      if !conditions.is_empty() {
        return None
      }
      blocks.push(
        (key, items.map(item => (item.path, item.alias_.map(pair => pair.0)))),
      )
    }
  }
  let modern : Map[String, Array[(String, String?)]] = Map([])
  for (key, imports) in blocks {
    let combined = modern.get(key).unwrap_or([])
    for entry in imports {
      combined.push(entry)
    }
    modern[key] = combined
  }
  let selected : Array[(String, String?)] = []
  let aliases : Array[(String, String?)] = []
  // Scoped imports replace source bindings for the same package path.
  for key in ["source", "test", "wbtest"] {
    let items = modern.get(key).unwrap_or([])
    for entry in items {
      aliases.push(entry)
    }
    for entry in legacy.get(key).unwrap_or(items) {
      selected.push(entry)
    }
  }
  let modern_aliases : Map[String, String?] = Map([])
  for (path, alias_) in pkg_last_path_entries(aliases) {
    modern_aliases[path] = alias_
  }
  let entries : Array[(String, String?)] = []
  let bindings : Map[String, String] = Map([])
  for (path, legacy_alias) in pkg_last_path_entries(selected) {
    let alias_ = match modern_aliases.get(path) {
      Some(Some(name)) => Some(name)
      _ => legacy_alias
    }
    let name = pkg_import_alias(path, alias_)
    match bindings.get(name) {
      Some(previous) => {
        if previous != path {
          return None
        }
        // Repeating the same identity cannot change its purity or scope.
        continue
      }
      None => ()
    }
    bindings[name] = path
    entries.push((path, alias_))
  }
  Some(entries)
}

///|
/// Preserve the final occurrence of each package path, as Moon does.
fn pkg_last_path_entries(
  entries : Array[(String, String?)],
) -> Array[(String, String?)] {
  let last : Map[String, Int32] = Map([])
  for i, (path, _) in entries {
    last[path] = i
  }
  let result = []
  for i, entry in entries {
    if last.get(entry.0) == Some(i) {
      result.push(entry)
    }
  }
  result
}

///|
fn pkg_import_alias(path : String, alias_ : String?) -> String {
  alias_.unwrap_or(path.split("/").last().unwrap().to_owned())
}

///|
/// Decode legacy import values without treating malformed identities as pure.
fn pkg_legacy_import_entries(
  value : @moon_config.Expr,
) -> Array[(String, String?)]? {
  guard value is @moon_config.Expr::Array(items~, ..) else { return None }
  let entries : Array[(String, String?)] = []
  for item in items {
    match item {
      @moon_config.Expr::String(str~, ..) => entries.push((str, None))
      @moon_config.Expr::Map(fields~, ..) => {
        let mut path : String? = None
        let mut alias_ : String? = None
        for field in fields {
          if field.key == "path" || field.key == "alias" {
            guard field.value is @moon_config.Expr::String(str~, ..) else {
              return None
            }
            if field.key == "path" {
              if path is Some(_) {
                return None
              }
              path = Some(str)
            } else {
              if alias_ is Some(_) {
                return None
              }
              alias_ = Some(str)
            }
          }
        }
        guard path is Some(path) else { return None }
        entries.push((path, alias_))
      }
      _ => return None
    }
  }
  Some(entries)
}

///|
fn pkg_json_import_entries(
  text : String,
  key : String,
) -> Array[(String, String?)] {
  pkg_json_import_resolution(text, key).unwrap_or([])
}

///|
fn pkg_json_import_resolution(
  text : String,
  key : String,
) -> Array[(String, String?)]? {
  let json = @json.parse(text) catch { _ => return None }
  guard json is Object(fields) else { return None }
  let entries = match fields.get(key) {
    None => return Some([])
    Some(Array(entries)) => entries
    _ => return None
  }
  let imports : Array[(String, String?)] = []
  for entry in entries {
    match entry {
      String(path) => imports.push((path, None))
      Object(obj) => {
        guard json_field_string(obj, "path") is Some(path) else { return None }
        let alias_ = match obj.get("alias") {
          None => None
          Some(String(name)) => Some(name)
          _ => return None
        }
        imports.push((path, alias_))
      }
      _ => return None
    }
  }
  Some(imports)
}

///|
fn pkg_self_alias(dir : String, module_name : String?) -> String {
  let name = if dir == "." { module_name.unwrap_or(dir) } else { dir }
  match name.rev_find("/") {
    Some(slash) => name[slash + 1:].to_owned()
    None => name
  }
}

///|
/// Read imports visible to the requested compilation scope. Preserve
/// external identities: qualifier spelling alone never establishes purity.
async fn pkg_import_map(
  root : String,
  dir : String,
  module_name : String?,
  pkg_dirs : Map[String, Bool],
  scope : String,
) -> Map[String, String] {
  let imports : Map[String, String] = Map([])
  let abs = if dir == "." { root } else { path_join(root, dir) }
  let text_pkg = path_join(abs, "moon.pkg")
  let json_pkg = path_join(abs, "moon.pkg.json")
  let raw_entries : Array[(String, String?)] = []
  if @fs.exists(text_pkg) {
    let text = @fs.read_file(text_pkg).text() catch { _ => return Map([]) }
    guard pkg_text_import_resolution(text, scope) is Some(entries) else {
      return Map([])
    }
    for entry in entries {
      raw_entries.push(entry)
    }
  } else if @fs.exists(json_pkg) {
    let text = @fs.read_file(json_pkg).text() catch { _ => return Map([]) }
    guard pkg_json_import_resolution(text, "import") is Some(entries) else {
      return Map([])
    }
    for entry in entries {
      raw_entries.push(entry)
    }
    if scope != "source" {
      guard pkg_json_import_resolution(text, "\{scope}-import") is Some(entries) else {
        return Map([])
      }
      for entry in entries {
        raw_entries.push(entry)
      }
    }
  }
  for (path, as_name) in raw_entries {
    let bound_alias = pkg_import_alias(path, as_name)
    let mut resolved = path
    match module_name {
      Some(name) => {
        let prefix = name + "/"
        if path == name {
          resolved = "."
        } else if path.has_prefix(prefix) {
          let rest = path[prefix.length():].to_owned()
          if pkg_dirs.contains(rest) {
            resolved = rest
          }
        }
      }
      None => ()
    }
    imports[bound_alias] = resolved
  }
  let self_alias = pkg_self_alias(dir, module_name)
  // Black-box tests implicitly import the package under its short name.
  // Explicit dependencies with that alias can bind differently in Moon;
  // Withhold only the ambiguous alias; unrelated resolved bindings remain
  // useful. Return before implicit self fallback can recreate the ambiguity.
  if scope == "test" && imports.get(self_alias) is Some(path) && path != dir {
    imports.remove(self_alias)
    return imports
  }
  if !imports.contains(self_alias) {
    imports[self_alias] = dir
  }
  imports
}

///|
/// Three-valued evaluation for generated bindings. The purity analysis
/// intentionally treats conditional imports more conservatively.
fn import_condition_value(
  condition : @moon_config.Condition,
  target : String?,
) -> Bool? {
  match condition {
    Bool(value) => Some(value)
    Target("native" | "js" | "wasm" | "wasm-gc" | "llvm" as name) =>
      match target {
        Some("native" | "js" | "wasm" | "wasm-gc" | "llvm" as selected) =>
          Some(name == selected)
        _ => None
      }
    Target(_) => None
    Not(inner) => import_condition_value(inner, target).map(value => !value)
    All(items) => {
      let mut unknown = false
      for item in items {
        match import_condition_value(item, target) {
          Some(false) => return Some(false)
          None => unknown = true
          Some(true) => ()
        }
      }
      if unknown {
        None
      } else {
        Some(true)
      }
    }
    Any(items) => {
      let mut unknown = false
      for item in items {
        match import_condition_value(item, target) {
          Some(true) => return Some(true)
          None => unknown = true
          Some(false) => ()
        }
      }
      if unknown {
        None
      } else {
        Some(false)
      }
    }
  }
}

///|
fn import_alias_for(
  entries : Array[(String, String?)],
  dependency : String,
) -> String? {
  for (path, alias_) in entries {
    if path == dependency {
      return Some(pkg_import_alias(path, alias_))
    }
  }
  None
}

///|
/// The flag blocks insertion for existing or uncertain bindings. Only
/// (false, None) permits an edit. Never guess an unknown target.
fn resolve_binding(
  parsed : @moon_config.ParseResult,
  dependency : String,
  reserved_alias : String?,
  scope : String,
  target~ : String? = None,
) -> (Bool, String?) {
  if !parsed.diagnostics.errors.is_empty() {
    return (true, None)
  }
  let unconditional : Array[@moon_config.Statement] = []
  let conditional : Array[@moon_config.ImportItem] = []
  for statement in parsed.ast.0 {
    if statement
      is @moon_config.Statement::Import(
        items~,
        kind~,
        conditions~,
        keyword_loc~,
        list_loc~,
        loc~,
      ) {
      let visible = match kind {
        Normal => true
        Test => scope == "test"
        Wbtest => scope == "wbtest"
      }
      if visible && !conditions.is_empty() {
        // Multiple cfg attributes are conjunctive. One definitely false
        // attribute suffices; unknown attributes never do.
        if conditions.any(condition => {
            condition.parsed is Some(parsed) &&
            import_condition_value(parsed, target) == Some(false)
          }) {
          continue
        }
        if conditions.all(condition => {
            condition.parsed is Some(parsed) &&
            import_condition_value(parsed, target) == Some(true)
          }) {
          // This normalization is local to this binding lookup. The purity
          // resolver still sees the original conditional statements.
          unconditional.push(
            @moon_config.Statement::Import(
              items~,
              kind~,
              conditions=[],
              keyword_loc~,
              list_loc~,
              loc~,
            ),
          )
          continue
        }
        conditional.append(items)
        continue
      }
    }
    unconditional.push(statement)
  }
  guard pkg_ast_import_resolution(unconditional, scope) is Some(entries) else {
    return (true, None)
  }
  let existing = import_alias_for(entries, dependency)
  // If the caller is about to add a fixed alias, it must be safe even when
  // the dependency is missing. A fresh alias is checked after insertion.
  let alias_ = match existing {
    Some(_) => existing
    None => reserved_alias
  }
  for item in conditional {
    if item.path == dependency ||
      Some(pkg_import_alias(item.path, item.alias_.map(pair => pair.0))) ==
      alias_ {
      return (true, None)
    }
  }
  (existing is Some(_), existing)
}

///|
fn legacy_source_list(
  parsed : @moon_config.ParseResult,
) -> @moon_config.Expr? raise {
  let mut legacy : @moon_config.Expr? = None
  for statement in parsed.ast.0 {
    let fields = match statement {
      @moon_config.Statement::Assign(field) => [field]
      @moon_config.Statement::Expr(
        @moon_config.Expr::Apply(name="options", args~, ..),
      ) => args
      _ => []
    }
    for field in fields {
      if field.key == "import" {
        if legacy is Some(_) {
          fail("multiple legacy import lists")
        }
        legacy = Some(field.value)
      }
    }
  }
  legacy
}

///|
/// A manifest location counts scalars while a String slice uses UTF-16.
fn legacy_insert_position(text : String, value : @moon_config.Expr) -> Int32? {
  guard pkg_legacy_import_entries(value) is Some(_) &&
    value is @moon_config.Expr::Array(loc~, ..) else {
    return None
  }
  let mut start = 0
  let mut scalar = 0
  for ch in text {
    if scalar == loc.start.cnum {
      break
    }
    start += ch.to_string().length()
    scalar += 1
  }
  if start < text.length() && text[start] == '[' {
    Some(start)
  } else {
    None
  }
}
