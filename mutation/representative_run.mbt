///|
fn unit_step(expr : @syntax.Expr, cursor : String) -> String? {
  guard ungroup(expr) is Infix(op~, lhs~, rhs=Constant(c=Int("1"), ..), ..) &&
    op.name is Ident(name~) &&
    name is ("+" | "-") &&
    simple_id(lhs) == Some(cursor) else {
    return None
  }
  Some(name)
}

///|
fn run_read(expr : @syntax.Expr) -> (String, @syntax.Expr, Bool)? {
  let (read, field) = match expr {
    Field(record~, accessor=Index(tuple_index=0, ..), ..) => (record, true)
    _ => (expr, false)
  }
  guard read is ArrayGet(array~, index~, ..) && simple_id(array) is Some(name) else {
    return None
  }
  Some((name, index, field))
}

///|
/// The comparison must establish equality with the exact neighbor the
/// loop advances to, on every iteration. A disjunction is insufficient.
fn adjacent_keys(cond : @syntax.Expr) -> (@syntax.Expr, @syntax.Expr)? {
  let condition = match ungroup(cond) {
    Infix(op~, rhs~, ..) if op.name is Ident(name="&&") => rhs
    other => other
  }
  zero_comparison(condition).bind(compared_keys)
}

///|
fn pushed_key(body : @syntax.Expr) -> @syntax.Expr? {
  let first = match body {
    Sequence(exprs~, ..) => exprs.head()
    _ => Some(body)
  }
  guard first is Some(DotApply(method_name~, args~, ..)) &&
    method_name.name == "push" &&
    args.to_array() is [{ kind: Positional, value, }] else {
    return None
  }
  match value {
    Tuple(exprs~, ..) if exprs.to_array() is [key, _] => Some(key)
    _ => Some(value)
  }
}

///|
/// Exchange the endpoints of an equal run. Keep the selected value even
/// for descending input, where the loop walks towards smaller indices.
fn Representatives::ordered_run(
  self : Representatives,
  finish : String,
  scan : @syntax.Expr,
  body : @syntax.Expr,
) -> Unit {
  guard scan
    is For(
      binders~,
      condition=Some(cond),
      body=step,
      for_else=Some(last),
      continue_block~,
      label=None,
      ..
    ) &&
    binders.to_array() is [(variable, initial)] &&
    simple_id(initial) is Some(start) &&
    finish != start &&
    continue_block.is_empty() &&
    simple_id(last) == Some(variable.name) &&
    ungroup(step) is Continue(args~, label=None, ..) &&
    args.to_array() is [advance] &&
    unit_step(advance, variable.name) is Some(direction) &&
    adjacent_keys(cond) is Some((lhs, rhs)) &&
    run_read(lhs) is Some((array, a, field)) &&
    run_read(rhs) is Some((other, b, field2)) &&
    array == other &&
    field == field2 &&
    self.params.get(array) is Some(Name(constr_id~, tys~, ..)) &&
    tys.to_array() is [element] &&
    constr_id.id is Ident(name=ty) &&
    is_indexed_source(ty) else {
    return
  }
  let key = match (field, element) {
    (true, Tuple(tys~, ..)) => tys.head()
    (false, _) => Some(element)
    _ => None
  }
  guard key.bind(representative_type) is Some(_) else { return }
  let cursor = variable.name
  guard (
      simple_id(a) == Some(cursor) && unit_step(b, cursor) == Some(direction)
    ) ||
    (simple_id(b) == Some(cursor) && unit_step(a, cursor) == Some(direction)) else {
    return
  }
  guard pushed_key(body).bind(run_read) is Some((source, index, projected)) &&
    array == source &&
    projected == field &&
    simple_id(index) is Some(selected) &&
    (selected == start || selected == finish) else {
    return
  }
  self.scanner.replace_expr(
    Representative,
    index,
    if selected == start {
      finish
    } else {
      start
    },
  )
}
