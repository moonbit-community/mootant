///|
#derive(Eq)
pub(all) enum OperatorGroup {
  Comparison
  Boolean
  Arithmetic
  Literal
  Condition
  Body
  Boundary
  Projection
  Algebraic
  Adt
  Unshare
  Callback
  Overshoot
  Schedule
  Force
  Representative
  Bitwise
  Shift
  Modulo
  Negation
}

///|
/// The opt-in selection for rediscovering an ID must include every group
/// that the option parser accepts, even when the project disables it.
pub fn operator_groups() -> Array[OperatorGroup] {
  [
    Comparison,
    Boolean,
    Arithmetic,
    Literal,
    Condition,
    Body,
    Boundary,
    Projection,
    Algebraic,
    Adt,
    Unshare,
    Callback,
    Overshoot,
    Schedule,
    Force,
    Representative,
    Bitwise,
    Shift,
    Modulo,
    Negation,
  ]
}

///|
pub fn operator_group_from_string(value : String) -> OperatorGroup raise {
  match value {
    "comparisons" => Comparison
    "boolean-logic" => Boolean
    "boolean-literal" | "boolean-literals" => Literal
    "conditions" => Condition
    "bodies" => Body
    _ => {
      let groups = operator_groups()
      for group in groups {
        if operator_group_name(group) == value {
          return group
        }
      }
      fail(
        "unknown operator group \{value} (expected one of " +
        groups.map(operator_group_name).join(", ") +
        ")",
      )
    }
  }
}

///|
pub fn operator_group_name(group : OperatorGroup) -> String {
  match group {
    Comparison => "comparison"
    Boolean => "boolean"
    Arithmetic => "arithmetic"
    Literal => "literal"
    Condition => "condition"
    Body => "body"
    Boundary => "boundary"
    Projection => "projection"
    Algebraic => "algebraic"
    Adt => "adt"
    Unshare => "unshare"
    Callback => "callback"
    Overshoot => "overshoot"
    Schedule => "schedule"
    Force => "force"
    Representative => "representative"
    Bitwise => "bitwise"
    Shift => "shift"
    Modulo => "modulo"
    Negation => "negation"
  }
}

///|
/// Groups enabled when neither `mootant.toml` nor `--operators` names a list.
/// The match is exhaustive on purpose: a new group joins the defaults only by
/// decision, never by falling through a leftover "not Body" test.
pub fn operator_group_default_enabled(group : OperatorGroup) -> Bool {
  match group {
    Comparison | Boolean | Arithmetic | Literal | Condition => true
    Body
    | Boundary
    | Projection
    | Algebraic
    | Adt
    | Unshare
    | Callback
    | Overshoot
    | Schedule
    | Force
    | Representative
    | Bitwise
    | Shift
    | Modulo
    | Negation => false
  }
}

///|
#derive(Eq)
pub(all) struct Mutation {
  path : String
  start : Int32
  end : Int32
  line : Int32
  column : Int32
  group : OperatorGroup
  original : String
  replacement : String
  visibility : MutantVisibility
}

///|
/// Visibility of the top-level declaration enclosing a mutant. Every
/// `pub` form — `pub`, `pub(all)`, `pub(open)`, ... — is public; `priv`
/// and the implicit default are private. `test` blocks carry no
/// visibility marker, so their mutants sit in their own bucket, outside
/// the public/private score split entirely.
#derive(Eq, Debug)
pub(all) enum MutantVisibility {
  Public
  Private
  Test
}

///|
pub fn visibility_name(visibility : MutantVisibility) -> String {
  match visibility {
    Public => "public"
    Private => "private"
    Test => "test"
  }
}

///|
/// A top-level block excluded from mutation discovery by a skip marker
/// (`#mootant.skip` or a `// mootant: skip` line comment).
pub(all) struct SkippedBlock {
  path : String
  line : Int32
}

///|
/// Source-only discovery, in stable traversal order. Byte ranges refer to
/// the exact UTF-8 encoding of the input string.
pub struct ScanResult {
  mutations : Array[Mutation]
  skipped_blocks : Array[SkippedBlock]
}
