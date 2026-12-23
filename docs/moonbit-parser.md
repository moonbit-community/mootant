# MoonBit parser integration note

## Status

`mootant` is now implemented entirely in MoonBit, and production candidate discovery uses the pinned `moonbitlang/parser@0.4.9` AST. AST diagnostics are surfaced as errors; discovery never silently falls back to lexical scanning.

The official `moonbitlang/parser` module exposes:

- `parse_string` and `parse_file`
- public MoonBit AST types
- expression variants such as infix operations, constants, conditionals, returns, calls, and function bodies
- source `Location` values
- visitor APIs for traversing and transforming syntax trees

This is enough structure for the syntax-aware mutation discovery implemented in `mutation/scanner.mbt`.

## Stability constraint

The parser repository explicitly describes the module as highly experimental and unstable. That remains the main integration risk even though mootant and the parser now share the same implementation language.

The parser dependency is pinned. `internal/source` owns parsing and position conversion for discovery, schemata, survivor indexing, and property amplification. Those visitors inspect the AST for different purposes. The runner consumes mootant-owned `Mutation` values.

## MoonBit boundary

`internal/source.parse(path, text)` returns the syntax tree, UTF-8 bytes and
scalar boundaries for the same source revision. Consumers reparse edited
source. Discovery surfaces diagnostics, schemata falls back to standalone
edits, and optional analysis skips unsupported input.

The mutation scanner returns byte-addressed edits and records declaration
visibility. `mutation/types.mbt` defines the current edit fields.

To use the pure scanner, import `"moonbit-community/mootant/mutation"` in `moon.pkg`.
Pass a logical path and source text. The optional predicate selects the
operator groups. Omitting it selects the CLI defaults.

```moonbit
test "preview an equality boundary edit" {
  let text = "fn below(x : Int) -> Bool { x < 10 }"
  let scan = @mutation.scan("limits.mbt", text, enabled=group => group == Boundary)
  assert_eq(scan.mutations.length(), 1)
  let edited = @mutation.apply_mutation(text, scan.mutations[0])
  assert_eq(edited, "fn below(x : Int) -> Bool { x <= 10 }")
}
```

`scan.skipped_blocks` records skipped declarations. The CLI owns the
following concerns outside the library.

- module and source discovery
- include/exclude configuration
- temporary-workspace isolation
- `moon check` / `moon test`
- timeout handling and outcome classification
- reporting

This keeps parser churn local without introducing another language, process, or serialization protocol.

## Migration notes

1. Pin a known-good `moonbitlang/parser` version.
2. Discover the existing token mutations from `Expr::Infix` and boolean `Expr::Constant` nodes.
3. Traverse all implementations and nested expressions with the parser `IterVisitor` base traversal.
4. Convert the parser’s default Unicode-scalar source offsets to UTF-8 byte offsets only when constructing a `Mutation`; `apply_mutation` remains byte-safe.
5. Preserve `UNVIABLE` classification even for AST-produced candidates; syntax awareness does not guarantee type-correct mutations.
6. Add structural mutations through the AST path: function-body replacement, return-value replacement, conditional mutation, numeric constants, and call deletion/replacement.

The default `parse_string` lexer mode reports `Position.cnum` and `Position.bol` in Unicode-scalar/code-point units, not UTF-8 bytes or UTF-16 code units. `Position.column()` is `cnum - bol + 1`. The scanner therefore converts each parser offset through a UTF-8 boundary table before storing `Mutation.start` and `Mutation.end`.

## Decision

Do not grow the old lexical scanner with structural MoonBit grammar rules. Direct parser integration is now the default architecture: a pinned parser dependency behind the shared source parser and task-specific visitors.

## Projection candidates

The optional `types` argument of `@mutation.scan` accepts an immutable
package index built by `@mutation.package_types([(path, text), ...])`.
Include the scanned file in the index. Without it, declarations in the
current file are available. The CLI supplies all non-test sibling source
files even under `--file`, and only emits edits in selected files.

`projection` compares explicit type shapes, retaining package qualification,
generic arguments and tuple components. It edits one selector or argument at
a time. It skips unknown types, calls as receivers, shadowed parameters,
label puns and assignment targets. For a returned record, the annotated
destination can constrain reads such as `r.data.line` and `r.data.column`
even if `data` is imported. This is conservative syntax analysis. Moon
checks each edit in the target project before testing it.

## Algebraic alternatives

For a synchronous, non-raising function with one or two typed, required
parameters of the declared result type, `algebraic` tries whole-body
alternatives. Identity satisfies involution and idempotence. Left and
right projections satisfy associativity and idempotence. Integer min/max
and Boolean conjunction/disjunction also satisfy commutativity.
These statements concern the generated operations. The scanner cannot
infer an application's intended laws or rule out equivalent mutants.

Use `--operators algebraic --pbt-witness` to search eligible survivors
for a distinguishing input. A witness demonstrates a difference. Confirm
the expected answer from the contract before writing the regression.

## ADT branch results

`adt` follows declared result types into `match` and `if` branches, including
tuple elements and record fields. It edits the returned constructors, leaving
patterns and guards intact. A closed package enum supplies sibling tags.
Their argument types, field labels and mutability must agree. Unknown
external enum definitions and ambiguous package declarations supply no tags.

For `Option` and `Result`, the scanner can substitute a closed value for a
known scalar payload. It only discards a simple identifier, constant or
unit expression. An `Ok`/`Err` pair with the same payload type can change
tags without discarding the argument. An isolated constructor outside a
branch is left alone.

Projection and ADT edits use standalone classification. Algebraic bodies
can join the existing schemata batch. In mixed runs, edits that the batch
cannot encode return to their original slots in the standalone pass.

## Shared callback results

`unshare` changes a later read of `let y = f(x)` into another `f(x)`.
Only direct calls to function-typed parameters with simple arguments qualify.
A prior read must occur on the same evaluation path. A read in one match arm
does not justify an edit in another arm. Captures of the result by deferred
work, shadowed inputs, mutable locals and label puns are excluded. Each edit
is compiled separately. Check both the returned value and the call trace,
especially when a zero-argument initializer stores a result and returns it.

## Repeated callbacks

`callback` runs a direct call to a synchronous function parameter twice,
discarding the first result and using the second. It shares `unshare`'s
call evidence. Arguments must be positional literals or stable identifiers.
Partial applications, computed arguments, qualified calls and shadowed
callees do not qualify. A wildcard binding avoids introducing a reference
to a possibly shadowed `ignore`. The standalone runner exercises effects,
exceptions and state changes that value-only assertions can miss.

## Short-circuit lookahead

`overshoot` evaluates a unary Boolean predicate on at most one more item
before a decisive `break` or `return`. The original exit expression remains
outside the lookahead binding. End-of-input is checked before the extra call.
The scanner recognizes direct `if` and `guard` exits, including a negated
predicate. It uses the current iterator, a checked next array index, or the
recursive tail that the other branch passes to `continue`. Unindexed array
and string loops share one explicit iterator with the extra read, preserving
Unicode scalar boundaries. The runner applies each edit separately.

Record the predicate's input prefix or read the next iterator element after
success. Include empty inputs and a match at the final element as controls.

## Callback order

`schedule` changes the order of independent callback calls. A pair of
calls through the same parameter can evaluate the right side first while
returning the pair in its original order. Array visits and pointwise
writes can traverse backwards while using each index for the same element.
A list traversal that constructs cells from the mapped values can reverse
its input and reverse the result back. Folds, short-circuiting predicates
and append-based output loops do not have this shape.

Record a trace of distinct inputs as well as the result. For indexed
callbacks also check that the original index travels with the element.

## Premature forcing

`force` looks for zero-argument `.force()` calls on simple local receivers.
It can pull a demand out of a synchronous nullary closure, replacing the
original read with a fresh local, or force a cell in the alternative of an
`if` or a two-arm `match` that previously left it untouched. For each move,
the receiver must be in scope at the destination. Mutable receivers,
computed receivers and receivers bound inside the boundary are excluded.

The method name is source evidence for the protocol. The scanner cannot
prove memoization. Check a counter or `peek()` before the first demand and
again after partial consumption, when two equal final values can conceal
different amounts of work.

## Equivalent representatives

`representative` changes which member of an equality class is kept. It uses
the equality arm of a direct key comparison, an adjacent equal run in an
indexed source, or a key lookup whose slot is used to replace a stored
pair. The run must advance by one in the direction checked by the
comparison and return its final cursor. Key projections stay distinct
from the payload. A change to the representative leaves the retained
value in its original slot.

For a distinguishing test, use keys with equal ranks and different labels.
Have both `Eq` and `Compare` use only the rank. Check the retained label
directly, as a key equality assertion cannot distinguish it. Exercise
ascending and descending input independently.
