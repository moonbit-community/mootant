///|
/// The original call must still have a consumer. Only replace reads reached
/// after an earlier read on the same path, never a pair of sibling branches.
priv struct SharedResult {
  name : String
  call : String
  scanner : AstCandidateVisitor
  mut read : Bool
}

///|
fn Callbacks::record_unshare(
  self : Callbacks,
  name : String,
  init : @syntax.Expr,
  inputs : Array[String],
  body : @syntax.Expr,
) -> Unit {
  let bound = bound_names(body)
  guard !bound.names.contains(name) &&
    !inputs.any(x => x == name || bound.names.contains(x)) else {
    return
  }
  let uses = SharedResult::{
    name,
    call: self.scanner.expr_text(init),
    scanner: self.scanner,
    read: false,
  }
  @syntax.IterVisitor::visit_Expr(uses, body)
}

///|
fn SharedResult::branch(self : SharedResult, expr : @syntax.Expr) -> Unit {
  let before = self.read
  @syntax.IterVisitor::visit_Expr(self, expr)
  self.read = before
}

///|
impl @syntax.IterVisitor for SharedResult with fn visit_Expr(self, expr) {
  let visit = e => @syntax.IterVisitor::visit_Expr(self, e)
  match expr {
    Ident(id~, ..) if id.name is Ident(name~) && name == self.name => {
      if self.read {
        self.scanner.replace_expr(Unshare, expr, self.call)
      }
      self.read = true
    }
    If(cond~, ifso~, ifnot~, ..) => {
      visit(cond)
      self.branch(ifso)
      if ifnot is Some(e) {
        self.branch(e)
      }
    }
    Guard(cond~, otherwise~, body~, ..) => {
      visit(cond)
      if otherwise is Some(e) {
        self.branch(e)
      }
      visit(body)
    }
    Match(expr~, cases~, ..) => {
      visit(expr)
      for case_ in cases {
        self.branch(case_.body)
      }
    }
    Infix(op~, lhs~, rhs~, ..) if op.name is Ident(name="&&" | "||") => {
      visit(lhs)
      self.branch(rhs)
    }
    // Preserve lvalues and syntax positions that cannot contain a call.
    Mutate(field~, ..) => visit(field)
    ArraySet(index~, value~, ..) | ArrayAugmentedSet(index~, value~, ..) => {
      visit(index)
      visit(value)
    }
    Pipe(lhs~, ..) => visit(lhs)
    RevPipe(rhs~, ..) => visit(rhs)
    Defer(body~, ..)
    | ErrDefer(body~, ..)
    | LetFn(body~, ..)
    | LetAnd(body~, ..) => visit(body)
    Function(..)
    | While(..)
    | For(..)
    | ForEach(..)
    | ListComprehension(..)
    | Try(..)
    | LexScan(..)
    | Array(is_iter=true, ..)
    | ArraySpread(is_iter=true, ..) => ()
    _ => @syntax.IterVisitor::visit_Expr(@syntax.IterVisitor::base(self), expr)
  }
}

///|
impl @syntax.IterVisitor for SharedResult with fn visit_FieldDef(self, field) {
  if !field.is_pun {
    @syntax.IterVisitor::visit_Expr(self, field.expr)
  }
}

///|
impl @syntax.IterVisitor for SharedResult with fn visit_Argument(self, arg) {
  if arg.kind is (Positional | Labelled(_) | LabelledOption(..)) {
    @syntax.IterVisitor::visit_Expr(self, arg.value)
  }
}
