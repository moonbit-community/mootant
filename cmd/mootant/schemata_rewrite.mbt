///|
struct SchemataEntry {
  original_index : Int32
  mutant_id : Int32
  mutation : Mutation
}

///|
enum RewriteNodeKind {
  BodyNode
  IfCondNode
  ExprNode
}

///|
fn RewriteNodeKind::priority(self : RewriteNodeKind) -> Int32 {
  match self {
    BodyNode => 0
    IfCondNode => 1
    _ => 2
  }
}

///|
struct RewriteNode {
  kind : RewriteNodeKind
  start : Int32
  end : Int32
  muts : Array[SchemataEntry]
}

///|
struct SchemataRewriteResult {
  rewritten : String
  included_ids : Map[Int32, Bool]
  fallback_ids : Map[Int32, Bool]
  line_to_id : Map[Int32, Int32]
}

///|
struct IsExprDetector {
  mut found : Bool
}

///|
impl @syntax.IterVisitor for IsExprDetector with fn visit_Expr_Is(
  self,
  expr~,
  pat~,
  loc~,
) {
  ignore((expr, pat, loc))
  self.found = true
}

///|
fn expr_contains_is(expr : @syntax.Expr) -> Bool {
  let detector = IsExprDetector::{ found: false, }
  @syntax.IterVisitor::visit_Expr(detector, expr)
  detector.found
}

///|
fn span_key(start : Int32, end : Int32) -> String {
  "\{start}:\{end}"
}

///|
struct SchemataCollectVisitor {
  boundaries : Array[Int32]
  by_span : Map[String, Array[SchemataEntry]]
  claimed : Map[Int32, Bool]
  nodes : Array[RewriteNode]
  fallback_ids : Map[Int32, Bool]
  mut inside_const : Bool
  mut inside_infix : Bool
}

///|
fn SchemataCollectVisitor::take_matching(
  self : SchemataCollectVisitor,
  start : Int32,
  end : Int32,
  pred : (Mutation) -> Bool,
) -> Array[SchemataEntry] {
  let found : Array[SchemataEntry] = []
  match self.by_span.get(span_key(start, end)) {
    Some(entries) =>
      for entry in entries {
        if !self.claimed.contains(entry.mutant_id) && pred(entry.mutation) {
          self.claimed[entry.mutant_id] = true
          found.push(entry)
        }
      }
    None => ()
  }
  found
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Impl_TopLetDef(
  self,
  binder~,
  ty~,
  expr~,
  vis~,
  is_constant~,
  loc~,
  attrs~,
  doc~,
  is_declare~,
) {
  let prev = self.inside_const
  if is_constant {
    self.inside_const = true
  }
  @syntax.IterVisitor::visit_Impl_TopLetDef(
    @syntax.IterVisitor::base(self),
    binder~,
    ty~,
    expr~,
    vis~,
    is_constant~,
    loc~,
    attrs~,
    doc~,
    is_declare~,
  )
  self.inside_const = prev
}

///|
fn SchemataCollectVisitor::collect_body(
  self : SchemataCollectVisitor,
  decl_body : @syntax.DeclBody,
) -> Unit {
  guard decl_body is @syntax.DeclBody::DeclBody(expr~) else { return }
  let (start, end) = @source.loc_bytes(self.boundaries, expr.loc())
  let muts = self.take_matching(start, end, m => m.group is (Body | Algebraic))
  if muts.is_empty() {
    return
  }
  if self.inside_const {
    for entry in muts {
      self.fallback_ids[entry.mutant_id] = true
    }
    return
  }
  self.nodes.push({ kind: BodyNode, start, end, muts, })
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Impl_TopFuncDef(
  self,
  fun_decl~,
  decl_body~,
  where_clause~,
  loc~,
) {
  self.collect_body(decl_body)
  @syntax.IterVisitor::visit_Impl_TopFuncDef(
    @syntax.IterVisitor::base(self),
    fun_decl~,
    decl_body~,
    where_clause~,
    loc~,
  )
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Impl_TopImpl(
  self,
  self_ty~,
  trait_~,
  method_name~,
  quantifiers~,
  method_quantifiers~,
  params~,
  ret_ty~,
  err_ty~,
  nocancel_~,
  body~,
  vis~,
  loc~,
  attrs~,
  doc~,
) {
  self.collect_body(body)
  @syntax.IterVisitor::visit_Impl_TopImpl(
    @syntax.IterVisitor::base(self),
    self_ty~,
    trait_~,
    method_name~,
    quantifiers~,
    method_quantifiers~,
    params~,
    ret_ty~,
    err_ty~,
    nocancel_~,
    body~,
    vis~,
    loc~,
    attrs~,
    doc~,
  )
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Expr_If(
  self,
  cond~,
  ifso~,
  ifnot~,
  loc~,
) {
  let (cond_start, cond_end) = @source.loc_bytes(self.boundaries, cond.loc())
  let muts = self.take_matching(cond_start, cond_end, m => m.group == Condition)
  if !muts.is_empty() {
    if self.inside_const || expr_contains_is(cond) {
      for entry in muts {
        self.fallback_ids[entry.mutant_id] = true
      }
    } else {
      self.nodes.push({
        kind: IfCondNode,
        start: cond_start,
        end: cond_end,
        muts,
      })
    }
  }
  @syntax.IterVisitor::visit_Expr_If(
    @syntax.IterVisitor::base(self),
    cond~,
    ifso~,
    ifnot~,
    loc~,
  )
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Expr_Infix(
  self,
  op~,
  lhs~,
  rhs~,
  loc~,
) {
  let inside_infix = self.inside_infix
  match op.name {
    @syntax.LongIdent::Ident(name~) => {
      let (op_start, op_end) = @source.loc_bytes(self.boundaries, op.loc)
      let muts = self.take_matching(op_start, op_end, m => {
        m.group is (Comparison | Boundary | Arithmetic | Boolean)
      })
      if !muts.is_empty() {
        let logical = name == "&&" || name == "||"
        // Changing && to || (or vice versa) can re-associate with an enclosing
        // infix. A match at this node would fence off that part of the source.
        let unsafe_context = logical &&
          (inside_infix || expr_contains_is(lhs) || expr_contains_is(rhs))
        if self.inside_const || unsafe_context {
          for entry in muts {
            self.fallback_ids[entry.mutant_id] = true
          }
        } else {
          let (start, end) = @source.loc_bytes(self.boundaries, loc)
          self.nodes.push({ kind: ExprNode, start, end, muts, })
        }
      }
    }
    _ => ()
  }
  self.inside_infix = true
  @syntax.IterVisitor::visit_Expr_Infix(
    @syntax.IterVisitor::base(self),
    op~,
    lhs~,
    rhs~,
    loc~,
  )
  self.inside_infix = inside_infix
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Expr_Unary(
  self,
  op~,
  expr~,
  loc~,
) {
  match op.name {
    @syntax.LongIdent::Ident(name~) => {
      let op_start = self.boundaries[op.loc.start.cnum]
      let op_end = self.boundaries[@source.unary_end(op.loc, name)]
      let muts = self.take_matching(op_start, op_end, m => m.group == Arithmetic)
      if !muts.is_empty() {
        if self.inside_const {
          for entry in muts {
            self.fallback_ids[entry.mutant_id] = true
          }
        } else {
          let (start, end) = @source.loc_bytes(self.boundaries, loc)
          self.nodes.push({ kind: ExprNode, start, end, muts, })
        }
      }
    }
    _ => ()
  }
  @syntax.IterVisitor::visit_Expr_Unary(
    @syntax.IterVisitor::base(self),
    op~,
    expr~,
    loc~,
  )
}

///|
impl @syntax.IterVisitor for SchemataCollectVisitor with fn visit_Expr_Constant(
  self,
  c~,
  loc~,
) {
  match c {
    @syntax.Constant::Bool(_) => {
      let (start, end) = @source.loc_bytes(self.boundaries, loc)
      let muts = self.take_matching(start, end, m => m.group == Literal)
      if !muts.is_empty() {
        if self.inside_const {
          for entry in muts {
            self.fallback_ids[entry.mutant_id] = true
          }
        } else {
          self.nodes.push({ kind: ExprNode, start, end, muts, })
        }
      }
    }
    _ => ()
  }
  @syntax.IterVisitor::visit_Expr_Constant(
    @syntax.IterVisitor::base(self),
    c~,
    loc~,
  )
}

///|
fn compare_rewrite_nodes(a : RewriteNode, b : RewriteNode) -> Int32 {
  if a.start != b.start {
    return a.start - b.start
  }
  if a.end != b.end {
    return b.end - a.end
  }
  a.kind.priority() - b.kind.priority()
}

///|
fn node_contains(outer : RewriteNode, inner : RewriteNode) -> Bool {
  outer.start <= inner.start && inner.end <= outer.end
}

///|
struct SchemataEmitter {
  bytes : Bytes
  active_fn : String
  nodes : Array[RewriteNode]
  children : Array[Array[Int32]]
  out : StringBuilder
  mut line : Int32
  included_ids : Map[Int32, Bool]
  fallback_ids : Map[Int32, Bool]
  line_to_id : Map[Int32, Int32]
}

///|
fn SchemataEmitter::write(self : SchemataEmitter, text : String) -> Unit {
  self.out.write_string(text)
  let mut i = 0
  while i < text.length() {
    if text.code_unit_at(i) == '\n' {
      self.line = self.line + 1
    }
    i = i + 1
  }
}

///|
fn SchemataEmitter::write_slice(
  self : SchemataEmitter,
  start : Int32,
  end : Int32,
) -> Unit {
  if end <= start {
    return
  }
  self.write(@utf8.decode_lossy(self.bytes[start:end]))
}

///|
fn SchemataEmitter::emit_span(
  self : SchemataEmitter,
  start : Int32,
  end : Int32,
  child_indices : Array[Int32],
) -> Unit {
  let mut cursor = start
  for idx in child_indices {
    let child = self.nodes[idx]
    if child.start < cursor || child.end > end {
      // Defensive: skip overlapping malformed spans and push to fallback.
      for entry in child.muts {
        self.fallback_ids[entry.mutant_id] = true
      }
      continue
    }
    self.write_slice(cursor, child.start)
    self.emit_node(idx)
    cursor = child.end
  }
  self.write_slice(cursor, end)
}

///|
fn SchemataEmitter::emit_node(self : SchemataEmitter, idx : Int32) -> Unit {
  let node = self.nodes[idx]
  let expression = !(node.kind is BodyNode)
  if expression {
    self.write("(")
  }
  self.write("match \{self.active_fn}() {\n")
  for entry in node.muts {
    let mutation = entry.mutation
    if mutation.start < node.start || mutation.end > node.end {
      self.fallback_ids[entry.mutant_id] = true
      continue
    }
    // Only one ID is active. Its arm needs the exact source edit, with no
    // instrumentation of nested sites. Keeping the operands inline leaves
    // precedence, short-circuiting and evaluation order to the compiler.
    self.included_ids[entry.mutant_id] = true
    let first_line = self.line
    self.write("  \{entry.mutant_id} => (")
    self.write_slice(node.start, mutation.start)
    self.write(mutation.replacement)
    self.write_slice(mutation.end, node.end)
    self.write(") \{schemata_tag_prefix}\{entry.mutant_id}\n")
    for line in first_line..<self.line {
      self.line_to_id[line] = entry.mutant_id
    }
  }
  // A bare identifier in braces can be parsed as a record pun in MoonBit.
  // Only a function body needs the block form for a sequence of statements.
  self.write(if expression { "  _ => (\n" } else { "  _ => {\n" })
  self.emit_span(node.start, node.end, self.children[idx])
  self.write(if expression { "\n  )\n})" } else { "\n  }\n}" })
}

///|
/// Rewrite one source file with mutant schemata for the active entries in
/// `entries`. Entries that cannot be safely represented in schemata are
/// returned in `fallback_ids` rather than dropped.
fn rewrite_file_schemata(
  path : String,
  source : String,
  entries : Array[SchemataEntry],
  active_fn : String,
) -> SchemataRewriteResult {
  let fallback_ids : Map[Int32, Bool] = Map([])
  if entries.is_empty() {
    return {
      rewritten: source,
      included_ids: Map([]),
      fallback_ids,
      line_to_id: Map([]),
    }
  }
  let { impls, bytes, boundaries, } = @source.parse(path, source) catch {
    _ => {
      for entry in entries {
        fallback_ids[entry.mutant_id] = true
      }
      return {
        rewritten: source,
        included_ids: Map([]),
        fallback_ids,
        line_to_id: Map([]),
      }
    }
  }
  let by_span : Map[String, Array[SchemataEntry]] = Map([])
  for entry in entries {
    let key = span_key(entry.mutation.start, entry.mutation.end)
    match by_span.get(key) {
      Some(list) => list.push(entry)
      None => by_span[key] = [entry]
    }
  }
  let collector = SchemataCollectVisitor::{
    boundaries,
    by_span,
    claimed: Map([]),
    nodes: [],
    fallback_ids,
    inside_const: false,
    inside_infix: false,
  }
  impls.each(impl_ => @syntax.IterVisitor::visit_Impl(collector, impl_))
  for entry in entries {
    if !collector.claimed.contains(entry.mutant_id) {
      collector.fallback_ids[entry.mutant_id] = true
    }
  }
  if collector.nodes.is_empty() {
    return {
      rewritten: source,
      included_ids: Map([]),
      fallback_ids: collector.fallback_ids,
      line_to_id: Map([]),
    }
  }
  collector.nodes.sort_by(compare_rewrite_nodes)
  let count = collector.nodes.length()
  let children : Array[Array[Int32]] = Array::makei(count, _ => [])
  let roots : Array[Int32] = []
  let stack : Array[Int32] = []
  for i in 0..<count {
    let node = collector.nodes[i]
    while !stack.is_empty() {
      let top = stack[stack.length() - 1]
      if node_contains(collector.nodes[top], node) {
        break
      }
      ignore(stack.pop())
    }
    if stack.is_empty() {
      roots.push(i)
    } else {
      let parent = stack[stack.length() - 1]
      children[parent].push(i)
    }
    stack.push(i)
  }
  let emitter = SchemataEmitter::{
    bytes,
    active_fn,
    nodes: collector.nodes,
    children,
    out: StringBuilder(),
    line: 1,
    included_ids: Map([]),
    fallback_ids: collector.fallback_ids,
    line_to_id: Map([]),
  }
  emitter.emit_span(0, bytes.length(), roots)
  {
    rewritten: emitter.out.to_string(),
    included_ids: emitter.included_ids,
    fallback_ids: emitter.fallback_ids,
    line_to_id: emitter.line_to_id,
  }
}
