///|
/// The first versioned input set includes Markdown doctests. Even if none
/// exist now, an unversioned report may have relied on one since deleted.
let fingerprint_set_version : Int32 = 1

///|
/// A prior run's report, distilled for --iterate reuse decisions.
struct PriorReport {
  schema : Int32
  mootant_version : String?
  moon_version : String?
  target : String?
  test_scope : String?
  files : Map[String, String]
  mutants : Map[String, (Outcome, Array[Kill]?, Bool)]
}

///|
fn json_string(value : Json) -> String? {
  match value {
    String(s) => Some(s)
    _ => None
  }
}

///|
fn json_field_string(fields : Map[String, Json], name : String) -> String? {
  match fields.get(name) {
    Some(value) => json_string(value)
    None => None
  }
}

///|
fn outcome_from_name(name : String) -> Outcome? {
  match name {
    "KILLED" => Some(Killed)
    "SURVIVED" => Some(Survived)
    "TIMEOUT" => Some(Timeout)
    "UNVIABLE" => Some(Unviable)
    _ => None
  }
}

///|
/// The settings that select which engine may produce a verdict.
fn configured_mutation_engine(schemata : Bool) -> String {
  if schemata {
    "schemata:hover=\{hover_prune_enabled()},direct=\{direct_runner_enabled()}"
  } else {
    "per-mutant"
  }
}

///|
/// Reuse only a complete report from the same engine configuration.
/// A report without an engine key may predate schemata correctness fixes.
async fn load_prior_report(
  path : String,
  mutation_engine~ : String = "per-mutant",
) -> PriorReport? {
  let text = @fs.read_file(path).text() catch { _ => return None }
  let json = @json.parse(text) catch { _ => return None }
  guard json is Object(top) else { return None }
  let schema = match json_field_string_or_number(top, "schema") {
    Some(n) => n
    None => return None
  }
  guard schema == 4 &&
    json_field_string_or_number(top, "files_version") ==
    Some(fingerprint_set_version) &&
    json_field_string(top, "execution") == Some("completed") &&
    json_field_string(top, "mutation_engine") == Some(mutation_engine) &&
    prior_selection_complete(top) else {
    return None
  }
  match top.get("target") {
    Some(Null) | Some(String(_)) => ()
    _ => return None
  }
  let files : Map[String, String] = Map([])
  guard top.get("files") is Some(Object(fingerprints)) &&
    top.get("mutants") is Some(Array(rows)) else {
    return None
  }
  for path, value in fingerprints {
    guard value is String(hash) else { return None }
    files[path] = hash
  }
  let mutants = Map([])
  for row in rows {
    guard parse_prior_mutant(row) is Some((mutation, outcome, kills, amplified)) else {
      return None
    }
    let key = mutation_identity(mutation)
    if mutants.contains(key) {
      return None
    }
    mutants[key] = (outcome, kills, amplified)
  }
  Some({
    schema,
    mootant_version: json_field_string(top, "mootant_version"),
    moon_version: json_field_string(top, "moon_version"),
    target: json_field_string(top, "target"),
    test_scope: json_field_string(top, "test_scope"),
    files,
    mutants,
  })
}

///|
fn json_field_string_or_number(
  fields : Map[String, Json],
  name : String,
) -> Int32? {
  match fields.get(name) {
    Some(Number(n, ..)) if n >= 0.0 &&
      n <= 2147483647.0 &&
      n.to_int().to_double() == n => Some(n.to_int())
    _ => None
  }
}

///|
/// A completed report must describe a coherent final selection. Treat
/// malformed or partial metadata as a cache miss rather than guessing.
fn prior_selection_complete(top : Map[String, Json]) -> Bool {
  guard json_field_string(top, "run_id") is Some(run_id) && run_id != "" else {
    return false
  }
  guard top.get("diagnostics") is Some(_) else { return false }
  guard top.get("selection") is Some(Object(selection)) &&
    top.get("mutants") is Some(Array(mutants)) else {
    return false
  }
  guard json_field_string_or_number(selection, "version") == Some(1) else {
    return false
  }
  guard json_field_string_or_number(selection, "discovered") is Some(discovered) &&
    json_field_string_or_number(selection, "diff_excluded")
    is Some(diff_excluded) &&
    json_field_string_or_number(selection, "target_inactive") is Some(inactive) &&
    json_field_string_or_number(selection, "shard_excluded")
    is Some(shard_excluded) &&
    json_field_string_or_number(selection, "selected") is Some(selected) &&
    json_field_string_or_number(selection, "classified") is Some(classified) &&
    json_field_string_or_number(top, "inactive_mutants") == Some(inactive) else {
    return false
  }
  let by_id = json_field_string(selection, "scope") == Some("ids")
  let id_excluded = if by_id {
    guard json_field_string_or_number(selection, "id_excluded") is Some(count) else {
      return false
    }
    count
  } else {
    0
  }
  guard classified == selected &&
    selected == mutants.length() &&
    discovered.to_int64() ==
    diff_excluded.to_int64() +
    inactive.to_int64() +
    shard_excluded.to_int64() +
    id_excluded.to_int64() +
    selected.to_int64() else {
    return false
  }
  guard selection.get("shard") is Some(Null) && shard_excluded == 0 else {
    return false
  }
  match json_field_string(selection, "scope") {
    Some("configured") | Some("ids") =>
      selection.get("diff") is Some(Null) && diff_excluded == 0
    Some("diff") => {
      guard selection.get("diff") is Some(Object(diff)) else { return false }
      json_field_string(diff, "fingerprint_algorithm") == Some("fnv1a64-v1") &&
      json_field_string(diff, "validation") == Some("represented-new-side-v1") &&
      json_field_string(diff, "fingerprint") is Some(fingerprint) &&
      fingerprint.length() == 16
    }
    _ => false
  }
}

///|
fn parse_prior_mutant(json : Json) -> (Mutation, Outcome, Array[Kill]?, Bool)? {
  guard json is Object(fields) else { return None }
  guard fields.get("path") is Some(String(path)) else { return None }
  guard json_field_string_or_number(fields, "offset") is Some(start) &&
    json_field_string_or_number(fields, "end") is Some(end) &&
    start < end else {
    return None
  }
  guard fields.get("group") is Some(String(group_text)) else { return None }
  guard fields.get("original") is Some(String(original)) else { return None }
  guard fields.get("replacement") is Some(String(replacement)) else {
    return None
  }
  guard fields.get("outcome") is Some(String(outcome_text)) else { return None }
  guard json_field_string_or_number(fields, "line") is Some(line) &&
    line > 0 &&
    json_field_string_or_number(fields, "column") is Some(column) &&
    column > 0 else {
    return None
  }
  let group = operator_group_from_string(group_text) catch { _ => return None }
  guard outcome_from_name(outcome_text) is Some(outcome) else { return None }
  let amplified = match fields.get("amplified") {
    Some(True) => true
    Some(False) | None => false
    _ => return None
  }
  Some(
    (
      {
        path,
        start,
        end,
        line,
        column,
        group,
        original,
        replacement,
        // The parsed mutant only ever serves as an identity key; the
        // reused result reuses the current scan's mutation, whose
        // visibility is authoritative.
        visibility: Private,
      },
      outcome,
      kills_from_json(json),
      amplified,
    ),
  )
}

///|
/// True only when both fingerprint maps agree on the same file set and
/// hashes — a file added, removed, or edited in either direction makes
/// prior verdicts unverifiable.
fn fingerprints_match(
  prior : Map[String, String],
  current : Map[String, String],
) -> Bool {
  guard prior.length() == current.length() else { return false }
  for path, hash in prior {
    if current.get(path) != Some(hash) {
      return false
    }
  }
  true
}

///|
/// Only a validated report can serve lookups. Validation compares the whole
/// fingerprint set once per invocation, independent of the mutant count.
priv struct ReuseIndex {
  prior : PriorReport
}

///|
fn PriorReport::validate(
  self : PriorReport,
  files : Map[String, String],
  moon_version : String?,
  target : String?,
) -> ReuseIndex? {
  guard self.schema == 4 &&
    self.mootant_version == Some(mootant_version) &&
    moon_version is Some(_) &&
    self.moon_version == moon_version &&
    self.target == target &&
    self.test_scope == Some("module") &&
    fingerprints_match(self.files, files) else {
    return None
  }
  Some({ prior: self, })
}

///|
fn ReuseIndex::lookup(
  self : ReuseIndex,
  mutation : Mutation,
) -> MutationResult? {
  // Re-run amplified kills regardless of the current factor. They depend
  // on a different test budget and seed.
  guard self.prior.files.contains(mutation.path) &&
    self.prior.mutants.get(mutation_identity(mutation))
    is Some((outcome, kills, false)) &&
    outcome is (Killed | Unviable) else {
    return None
  }
  Some(
    verdict(
      mutation,
      outcome,
      reused=true,
      kills=if outcome is Killed { kills } else { None },
    ),
  )
}

///|
async fn iterate_reuse(
  output_dir : String,
  mutations : Array[Mutation],
  files : Map[String, String],
  moon_version : String?,
  target : String?,
  mutation_engine : String,
  journal~ : RunJournal? = None,
) -> Array[MutationResult?] {
  let path = path_join(output_dir, "report.json")
  guard load_prior_report(path, mutation_engine~) is Some(prior) &&
    prior.validate(files, moon_version, target) is Some(index) else {
    progress(
      journal,
      "Iterate: reusing 0/\{mutations.length()} verdicts (no compatible report at \{path})",
    )
    return Array::make(mutations.length(), None)
  }
  let reuse = mutations.map(m => index.lookup(m))
  let matched = reuse.iter().filter(item => item is Some(_)).count()
  progress(
    journal,
    "Iterate: reusing \{matched}/\{mutations.length()} verdicts from \{path}",
  )
  reuse
}
