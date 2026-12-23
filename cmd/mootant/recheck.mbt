///|
/// A report supplies identities to rediscover, never executable edits, test
/// commands or a cached verdict. Test inputs may have changed since that run.
priv struct Recheck {
  ids : Array[String]
  prior : Map[String, (String, String)]
  source_run_id : String?
  groups : Array[OperatorGroup]
  files : Map[String, Json]?
  target : String?
}

///|
async fn requested_recheck(root : String, log : RunJournal) -> Recheck? {
  let config = log.config
  if !config.rerun_survivors {
    if config.only.is_empty() {
      return None
    }
    // An ID can come from an opt-in group listed without writing a report.
    return Some({
      ids: config.only,
      prior: Map([]),
      files: None,
      source_run_id: None,
      target: config.target,
      groups: [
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
      ],
    })
  }
  let path = config.from_report.unwrap_or(path_join(log.dir, "report.json"))
  let json = @json.parse(@fs.read_file(path).text()) catch {
    err => fail("cannot read prior report \{path}: \{err}")
  }
  guard json is Object(top) &&
    top.get("schema") is Some(Number(4.0, ..)) &&
    json_field_string(top, "mootant_version") is Some(version) &&
    version != "" &&
    json_field_string(top, "execution") == Some("completed") &&
    json_field_string(top, "run_id") is Some(source_run_id) &&
    json_field_string(top, "module") == Some(root) &&
    prior_selection_complete(top) &&
    top.get("mutants") is Some(Array(rows)) else {
    fail("expected a completed mootant schema-4 report for \{root} in \{path}")
  }
  if log.expected_prior is Some(expected) && expected != source_run_id {
    fail(
      "prior report does not match last-run.json. Choose a known completed report with --from-report",
    )
  }
  let target = match top.get("target") {
    Some(Null) => None
    Some(String(value)) if value != "" && !value.has_prefix("-") => Some(value)
    _ => fail("invalid target in prior report")
  }
  let ids = []
  let prior = Map([])
  let groups = []
  let seen : Map[String, Bool] = Map([])
  for row in rows {
    guard parse_prior_mutant(row) is Some((mutation, outcome, _, _)) &&
      row is { "id": String(id), .. } &&
      id == mutation_id(mutation) &&
      !seen.contains(id) else {
      fail("invalid, mismatched or duplicate mutation ID in \{path}")
    }
    seen[id] = true
    if outcome is (Survived | Timeout) {
      ids.push(id)
      prior[id] = (mutation_identity(mutation), outcome_name(outcome))
      if !groups.contains(mutation.group) {
        groups.push(mutation.group)
      }
    }
  }
  guard config.target is None || config.target == target else {
    log.unverified = ids
    log.reason = Some("target_mismatch")
    fail(
      "unverified: target differs from the prior run. Use --only for a different target",
    )
  }
  guard !ids.is_empty() else {
    log.reason = Some("no_survivors")
    fail("no SURVIVED or TIMEOUT IDs to recheck in \{path}")
  }
  let files = match top.get("files") {
    Some(Object(map)) => Some(map)
    _ => None
  }
  Some({
    ids,
    prior,
    source_run_id: Some(source_run_id),
    groups,
    target,
    files,
  })
}

///|
/// Missing or ambiguous IDs cannot silently shrink a recheck. Preserve the
/// previous report so the user can correct the filters and retry.
fn select_recheck(
  mutations : Array[Mutation],
  request : Recheck,
  log : RunJournal,
) -> Array[Mutation] raise {
  let counts : Map[String, Int32] = Map([])
  for id in request.ids {
    counts[id] = 0
  }
  let selected = []
  for mutation in mutations {
    let id = mutation_id(mutation)
    guard counts.get(id) is Some(count) else { continue }
    if request.prior.get(id) is Some((identity, _)) &&
      identity != mutation_identity(mutation) {
      continue
    }
    counts[id] = count + 1
    selected.push(mutation)
  }
  let missing = request.ids.filter(id => counts.get(id) != Some(1))
  if !missing.is_empty() {
    log.unverified = missing
    log.reason = Some("missing_or_ambiguous_id")
    fail(
      "UNVERIFIED: " +
      missing.join(", ") +
      " missing or ambiguous after filtering. Check source offsets and run --list again",
    )
  }
  selected
}

///|
fn recheck_status(
  request : Recheck,
  results : Array[MutationResult],
  files : Map[String, String],
) -> Json {
  let changed = request.files.map(old => {
    let paths = []
    for path, hash in files {
      if json_field_string(old, path) != Some(hash) {
        paths.push(path)
      }
    }
    for path, _ in old {
      if !files.contains(path) {
        paths.push(path)
      }
    }
    paths.sort()
    paths
  })
  let rows = results.map(result => {
    let id = mutation_id(result.mutation)
    let previous = request.prior.get(id).map(p => p.1)
    let first_kill = result.kills.bind(kills => kills.get(0))
    Json::object({
      "id": Json(id),
      "path": Json(result.mutation.path),
      "line": Json(result.mutation.line),
      "column": Json(result.mutation.column),
      "killed_by": nullable(first_kill),
      "previous": nullable(previous),
      "outcome": Json(outcome_name(result.outcome)),
      "verified": Json(result.outcome == Killed),
    })
  })
  Json::object({
    "source_run_id": nullable(request.source_run_id),
    "changed_files": nullable(changed),
    "results": Json(rows),
  })
}
