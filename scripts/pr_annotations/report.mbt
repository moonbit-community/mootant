///|
/// Keep the consumer independent of the producer's in-memory run state.
priv struct Row {
  id : String
  path : String
  line : Int32
  group : String
  original : String
  replacement : String
  outcome : String
  visibility : String
  reused : Bool
}

///|
fn identity_id(
  path : String,
  start : Int32,
  end : Int32,
  original : String,
  replacement : String,
  group : String,
) -> String {
  let identity = [
    path,
    start.to_string(),
    end.to_string(),
    original,
    replacement,
    group,
  ].join("\u{0}")
  let mut hash = 0xcbf29ce484222325UL
  for byte in @utf8.encode(identity) {
    hash = (hash ^ byte.to_uint64()) * 0x100000001b3UL
  }
  "m-" + hash.to_string(radix=16).pad_start(16, '0')
}

///|
fn validate_row(
  fields : Map[String, Json],
  files : Map[String, Json],
) -> Row raise {
  let path = source_path(required(fields, "path"))
  guard path.has_suffix(".mbt") && files.contains(path) else {
    raise Invalid("mutant source missing from file fingerprints")
  }
  let line = integer(required(fields, "line"), "mutant line", min=1)
  ignore(integer(required(fields, "column"), "mutant column", min=1))
  let start = count(fields, "offset")
  let end = count(fields, "end")
  guard end > start else { raise Invalid("invalid mutant span") }
  let group = text(required(fields, "group"), "mutant group")
  let operator = @mutation.operator_group_from_string(group) catch {
    _ => raise Invalid("invalid mutant group")
  }
  guard @mutation.operator_group_name(operator) == group else {
    raise Invalid("invalid mutant group")
  }
  guard required(fields, "original") is String(original) &&
    !original.contains("\u{0}") &&
    required(fields, "replacement") is String(replacement) &&
    !replacement.contains("\u{0}") else {
    raise Invalid("invalid mutant edit")
  }
  let id = mutant_id(required(fields, "id"))
  guard id == identity_id(path, start, end, original, replacement, group) else {
    raise Invalid("mutant ID does not match the reported identity")
  }
  guard required(fields, "outcome") is String(outcome) &&
    outcome is ("KILLED" | "SURVIVED" | "TIMEOUT" | "UNVIABLE") else {
    raise Invalid("unknown mutant outcome")
  }
  guard required(fields, "visibility") is String(visibility) &&
    visibility is ("public" | "private" | "test") else {
    raise Invalid("invalid mutant visibility")
  }
  let reused = match required(fields, "reused") {
    True if outcome is ("KILLED" | "UNVIABLE") => true
    False => false
    _ => raise Invalid("invalid mutant reuse")
  }
  duration(required(fields, "duration_ms"))
  { id, path, line, group, original, replacement, outcome, visibility, reused, }
}

///|
priv struct Tally {
  mut killed : Int32
  mut survived : Int32
  mut timeout : Int32
  mut unviable : Int32
}

///|
fn Tally::new() -> Tally {
  { killed: 0, survived: 0, timeout: 0, unviable: 0, }
}

///|
fn Tally::record(self : Tally, row : Row) -> Unit {
  match row.outcome {
    "KILLED" => self.killed += 1
    "SURVIVED" => self.survived += 1
    "TIMEOUT" => self.timeout += 1
    _ => self.unviable += 1
  }
}

///|
fn Tally::verify(
  self : Tally,
  summary : Map[String, Json],
  split~ : Bool = false,
) -> Unit raise {
  let viable = self.killed + self.survived + self.timeout
  if split && count(summary, "mutants") != viable + self.unviable {
    raise Invalid("inconsistent visibility mutant count")
  }
  for
    (name, n) in [
      ("killed", self.killed),
      ("survived", self.survived),
      ("timeout", self.timeout),
      ("unviable", self.unviable),
    ] {
    guard count(summary, name) == n else {
      raise Invalid("inconsistent " + name + " count")
    }
  }
  let expected = if viable == 0 {
    100.0
  } else {
    100.0 * self.killed.to_double() / viable.to_double()
  }
  guard required(summary, "score") is Number(score, ..) &&
    score >= 0.0 &&
    score <= 100.0 &&
    (score - expected).abs() <=
    1.0e-12 * (if expected < 1.0 { 1.0 } else { expected }) else {
    raise Invalid("inconsistent mutation score")
  }
}

///|
fn check_summary(
  summary : Map[String, Json],
  rows : Array[Json],
  expected : Manifest,
  inactive : Map[String, Bool],
) -> Array[Row] raise {
  let total = Tally::new()
  let public = Tally::new()
  let private = Tally::new()
  let kinds : Map[String, Int32] = {
    "property": 0,
    "snapshot": 0,
    "doc_test": 0,
    "assertion": 0,
  }
  let mut property_only = 0
  let mut reused = 0
  let seen : Map[String, Bool] = Map([])
  let candidates = []
  for value in rows {
    guard value is Object(fields) else { raise Invalid("invalid mutant") }
    let row = validate_row(fields, expected.files)
    guard !inactive.contains(row.path) else {
      raise Invalid("mutant in inactive file")
    }
    guard !seen.contains(row.id) else { raise Invalid("duplicate mutant ID") }
    seen[row.id] = true
    guard expected.lines.get(row.id) == Some(row.line) else {
      raise Invalid("mismatched selected mutant IDs or lines")
    }
    total.record(row)
    match row.visibility {
      "public" => public.record(row)
      "private" => private.record(row)
      _ => ()
    }
    if row.reused {
      reused += 1
    }
    if row.outcome == "KILLED" {
      let kills = array_field(fields, "killed_by")
      let mut only = !kills.is_empty()
      for kill in kills {
        let kind = match kill {
          { "kind": "Property", .. } => "property"
          { "kind": "Snapshot", .. } => "snapshot"
          { "kind": "DocTest", .. } => "doc_test"
          { "kind": "Assertion", .. } => "assertion"
          _ => raise Invalid("unknown kill attribution kind")
        }
        if kind != "property" {
          only = false
        }
        kinds[kind] = kinds[kind] + 1
      }
      if only {
        property_only += 1
      }
    } else if fields.contains("killed_by") {
      raise Invalid("unexpected kill attribution")
    }
    if row.outcome is ("SURVIVED" | "TIMEOUT") {
      candidates.push(row)
    }
  }
  total.verify(summary)
  public.verify(object_field(summary, "score_public"), split=true)
  private.verify(object_field(summary, "score_private"), split=true)
  guard count(summary, "reused") == reused else {
    raise Invalid("inconsistent reuse count")
  }
  let counts = object_field(summary, "kills_by_kind")
  for kind, n in kinds {
    guard count(counts, kind) == n else {
      raise Invalid("inconsistent kill attribution count")
    }
  }
  guard count(summary, "property_only_kills") == property_only else {
    raise Invalid("inconsistent property-only count")
  }
  candidates
}

///|
fn verify_report(
  report : Map[String, Json],
  expected : Manifest,
) -> Array[Row] raise {
  guard count(report, "schema") == 4 &&
    required(report, "execution") == "completed" &&
    required(report, "diagnostics") is Null else {
    raise Invalid("expected a completed schema-4 report with null diagnostics")
  }
  for
    (key, want) in [
      ("run_id", Json(expected.run_id)),
      ("module", Json(expected.module_path)),
      ("target", expected.target),
      ("test_scope", expected.scope),
    ] {
    guard required(report, key) == want else {
      raise Invalid("mismatched " + key)
    }
  }
  ignore(text(required(report, "mootant_version"), "mootant version"))
  if report.get("moon_version") is Some(value) {
    ignore(text(value, "Moon version"))
  }
  guard fingerprints(report) == expected.files else {
    raise Invalid("mismatched source fingerprints")
  }
  let selection = diff_selection(report)
  guard selection == expected.selection else {
    raise Invalid("mismatched selection metadata")
  }
  let inactive_count = count(report, "inactive_mutants")
  guard inactive_count == count(selection, "target_inactive") &&
    (inactive_count == 0 || expected.target is String(_)) else {
    raise Invalid("inconsistent inactive mutant count")
  }
  let inactive : Map[String, Bool] = Map([])
  for value in array_field(report, "inactive_files") {
    let path = source_path(value)
    guard expected.files.contains(path) && !inactive.contains(path) else {
      raise Invalid("invalid inactive file")
    }
    inactive[path] = true
  }
  guard inactive.is_empty() == (inactive_count == 0) &&
    inactive.length() <= inactive_count else {
    raise Invalid("inconsistent inactive files")
  }
  guard array_field(report, "skipped_files").is_empty() else {
    raise Invalid("incomplete source discovery")
  }
  for key in ["baseline_duration_ms", "baseline_check_ms", "baseline_test_ms"] {
    duration(required(report, key))
  }
  let rows = array_field(report, "mutants")
  guard rows.length() == count(selection, "classified") else {
    raise Invalid("inconsistent mutant row count")
  }
  check_summary(object_field(report, "summary"), rows, expected, inactive)
}
