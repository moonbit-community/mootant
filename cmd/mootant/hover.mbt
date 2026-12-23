///|
fn hover_prune_enabled() -> Bool {
  @env.get_env_var("MOOTANT_NO_HOVER_PRUNE") != Some("1")
}

///|
/// Extract the first ```moonbit ... ``` code signature line from a hover
/// `contents` array returned by `moon ide hover --json`.
fn hover_code_signature(contents : Array[Json]) -> String? {
  for item in contents {
    guard item is String(text) else { continue }
    match text.find("```moonbit\n") {
      Some(start) => {
        let rest = text[start + 11:].to_owned()
        match rest.find("\n```") {
          Some(end) => {
            let sig = rest[:end].to_owned().trim().to_owned()
            if sig != "" {
              return Some(sig)
            }
          }
          None => ()
        }
      }
      None => ()
    }
  }
  None
}

///|
/// Only these reserved builtin type names identify the type from its hover
/// spelling. A user-defined Array can have the same spelling as core Array.
fn hover_add_without_sub(signature : String) -> Bool {
  if !signature.contains("(") {
    return false
  }
  let ret = match signature.rev_find(" -> ") {
    Some(pos) => signature[pos + 4:].to_owned().trim().to_owned()
    None => return false
  }
  ret == "String" || ret == "Bytes"
}

///|
fn hover_signature_at(fields : Map[String, Json], loc : String) -> String? {
  // The queried + occupies exactly one column. Ignore results from a
  // neighboring identifier or a hover protocol with different coordinates.
  guard loc.rev_find(":") is Some(column_sep) else { return None }
  let path_and_line = loc[:column_sep].to_owned()
  guard path_and_line.rev_find(":") is Some(line_sep) else { return None }
  let line = path_and_line[line_sep + 1:].to_owned()
  let column = @string.parse_int(loc[column_sep + 1:].to_owned()) catch {
    _ => return None
  }
  guard json_field_string(fields, "range") ==
    Some("\{line}:\{column}-\{line}:\{column + 1}") else {
    return None
  }
  guard fields.get("contents") is Some(Array(contents)) else { return None }
  hover_code_signature(contents)
}

///|
/// Parse JSON output from `moon ide hover --no-check --json`. Single-`--loc`
/// queries emit a JSON object `{range, contents}`; multi-`--loc` batch queries
/// emit a JSON array `[{loc, result: {range, contents}} | {loc, error}]`.
fn parse_hover_signatures(
  json_text : String,
  locs : Array[String],
) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  let trimmed = json_text.trim().to_owned()
  if trimmed == "" {
    return out
  }
  let parsed = @json.parse(trimmed) catch { _ => return out }
  match parsed {
    Object(fields) =>
      if locs.length() == 1 {
        if hover_signature_at(fields, locs[0]) is Some(sig) {
          out[locs[0]] = sig
        }
      }
    Array(items) =>
      for item in items {
        guard item is Object(entry) else { continue }
        guard entry.get("loc") is Some(String(loc)) else { continue }
        guard entry.get("result") is Some(Object(result)) else { continue }
        if hover_signature_at(result, loc) is Some(sig) {
          out[loc] = sig
        }
      }
    _ => ()
  }
  out
}

///|
/// Query `moon ide hover --no-check --json` on the already-checked `baseline`
/// workspace to statically classify `+ -> -` mutations on String and Bytes as
/// UNVIABLE before schemata packing. Best-effort: any unsupported target, old
/// toolchain, timeout, or parse failure silently yields an empty map.
async fn hover_prune_unviable(
  baseline : String,
  mutations : Array[Mutation],
  reuse : Array[MutationResult?],
  timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  journal~ : RunJournal? = None,
) -> Map[Int32, Bool] {
  let pruned : Map[Int32, Bool] = Map([])
  if !hover_prune_enabled() {
    return pruned
  }
  // `moon ide hover` rejects `--target all`; skip conservatively.
  if target == Some("all") {
    return pruned
  }
  // Orphan-rule guarantee applies to external modules, not moonbitlang/core itself.
  if module_name_of(baseline) == Some("moonbitlang/core") {
    return pruned
  }
  let candidates : Array[(Int32, String)] = []
  let unique_locs : Array[String] = []
  let seen_locs : Map[String, Bool] = Map([])
  for i in 0..<mutations.length() {
    if reuse[i] is Some(_) {
      continue
    }
    let m = mutations[i]
    if m.group == Arithmetic && m.original == "+" && m.replacement == "-" {
      let loc = "\{m.path}:\{m.line}:\{m.column}"
      candidates.push((i, loc))
      if !seen_locs.contains(loc) {
        seen_locs[loc] = true
        unique_locs.push(loc)
      }
    }
  }
  if unique_locs.is_empty() {
    return pruned
  }
  let sigs : Map[String, String] = Map([])
  let batch_size = 200
  let mut offset = 0
  while offset < unique_locs.length() {
    let end = if offset + batch_size < unique_locs.length() {
      offset + batch_size
    } else {
      unique_locs.length()
    }
    let batch : Array[String] = []
    let args : Array[String] = ["ide", "hover", "--no-check", "--json"]
    match target {
      Some(selected) => {
        args.push("--target")
        args.push(selected)
      }
      None => ()
    }
    for j in offset..<end {
      let loc = unique_locs[j]
      batch.push(loc)
      args.push("--loc")
      args.push(loc)
    }
    // `moon ide hover` returns exit code 1 when any single loc fails lookup,
    // while still emitting valid JSON for all other locs in the batch.
    let status = run_moon_command(
      baseline,
      args,
      timeout_ms,
      timeout_command,
      target=None,
      journal~,
      phase="hover",
    )
    if status != CommandTimeout {
      let raw = read_moon_output(baseline).unwrap_or("")
      for pair in parse_hover_signatures(raw, batch) {
        sigs[pair.0] = pair.1
      }
    }
    offset = end
  }
  for item in candidates {
    match sigs.get(item.1) {
      Some(sig) if hover_add_without_sub(sig) => pruned[item.0] = true
      _ => ()
    }
  }
  pruned
}
