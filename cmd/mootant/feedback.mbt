///|
#derive(ToJson)
priv struct FindingContext {
  function : String?
  before : String
  after : String
  recheck : Array[String]
}

///|
fn verification_status(
  results : Array[MutationResult],
  skipped : Array[SkippedFile],
) -> String {
  if !skipped.is_empty() {
    "incomplete"
  } else if results.is_empty() {
    "empty"
  } else if results.all(r => r.outcome == Unviable) {
    "no_viable"
  } else if results.any(r => r.outcome == Timeout || r.outcome == Survived) {
    "attention"
  } else {
    "passed"
  }
}

///|
/// Display only a bounded neighborhood. The byte span and complete edit
/// remain authoritative in the report, even for multiline replacements.
fn short_text(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    return text
  }
  let buf = StringBuilder()
  for c in text.iter().take(limit) {
    buf.write_char(c)
  }
  buf.write_string("…")
  buf.to_string()
}

///|
fn source_context(
  bytes : Bytes,
  start : Int32,
  end : Int32,
  edit : String,
) -> String {
  let mut left = start
  while left > 0 && bytes[left - 1] != b'\n' && start - left < 90 {
    left -= 1
  }
  let mut right = end
  while right < bytes.length() && bytes[right] != b'\n' && right - end < 90 {
    right += 1
  }
  let line = @utf8.decode_lossy(bytes[left:start]) +
    short_text(edit, 140) +
    @utf8.decode_lossy(bytes[end:right])
  line.trim().to_owned().replace_all(old="\n", new=" ↵ ")
}

///|
fn recheck_argv(config : Config, m : Mutation) -> Array[String] {
  let args = [
    config.executable,
    "--agent",
    "--dir",
    config.dir,
    "--only",
    mutation_id(m),
    "--operators",
    operator_group_name(m.group),
  ]
  if config.target is Some(target) {
    args.append(["--target", target])
  }
  if config.output_dir is Some(dir) {
    args.append(["--output-dir", dir])
  }
  if config.timeout_ms != 60000 {
    args.append(["--timeout", (config.timeout_ms / 1000).to_string()])
  }
  if config.timeout_multiplier is Some(n) {
    args.append(["--timeout-multiplier", n.to_string()])
  }
  if !config.schemata {
    args.push("--no-schemata")
  }
  if config.affected {
    args.push("--affected")
  }
  if config.pbt_witness {
    args.push("--pbt-witness")
  }
  if config.pbt_amplify is Some(n) {
    args.append(["--pbt-amplify", n.to_string()])
  }
  args
}

///|
/// Parse only files with actionable edits, once in discovery order.
async fn enrich_findings(
  report : JsonReport,
  results : Array[MutationResult],
  config : Config,
  log : RunJournal,
) -> Unit {
  let mut file = ""
  let mut bytes = b""
  let functions : Array[(Int32, Int32, String)] = []
  for i, result in results {
    let row = report.mutants[i]
    let diagnostic = if result.reused { None } else { log.evidence.get(row.id) }
    let m = result.mutation
    if !(result.outcome is (Survived | Timeout)) {
      if diagnostic is Some(_) &&
        (result.outcome == Unviable || result.kills is None) {
        report.mutants[i] = { ..row, diagnostic, }
      }
      continue
    }
    if file != m.path {
      file = m.path
      bytes = @fs.read_file(path_join(report.module_path, file)).binary()
      guard report.files.bind(map => map.get(file)) ==
        Some(fingerprint_hex(fnv1a(bytes))) else {
        fail("source changed before reporting: " + file)
      }
      let parsed = @source.parse(file, @utf8.decode(bytes))
      functions.clear()
      for item in parsed.impls {
        if item is @syntax.Impl::TopFuncDef(fun_decl~, ..) {
          let (start, end) = @source.loc_bytes(parsed.boundaries, item.loc())
          functions.push((start, end, fun_decl.name.name))
        }
      }
    }
    let mut name = None
    for (start, end, f) in functions {
      if start <= m.start && end >= m.end {
        name = Some(f)
        break
      }
    }
    let context : FindingContext = {
      function: name,
      before: source_context(bytes, m.start, m.end, m.original),
      after: source_context(bytes, m.start, m.end, m.replacement),
      recheck: recheck_argv(config, m),
    }
    report.mutants[i] = { ..row, context: Some(context), diagnostic, }
  }
}

///|
fn quote_argument(arg : String) -> String {
  if !arg.is_empty() &&
    arg
    .iter()
    .all(c => {
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      "-/._:".contains(c.to_string())
    }) {
    return arg
  }
  "'" + arg.replace_all(old="'", new="'\\''") + "'"
}

///|
fn agent_text(report : JsonReport, report_path : String) -> String {
  let out = StringBuilder()
  let s = report.summary
  let scope = report.selection
  out.write_string(
    "\{report.verification} | \{scope.scope} | selected \{scope.selected}/\{scope.discovered} | killed \{s.killed} | survived \{s.survived} | timeout \{s.timeout} | unviable \{s.unviable}\n",
  )
  if report.target is String(target) {
    out.write_string("Target: " + target + "\n")
  }
  if report.options is Some({ "files": Array(filters), .. }) &&
    !filters.is_empty() {
    out.write_string(
      "File filters: " + filters.map(f => f.stringify()).join(", ") + "\n",
    )
  }
  if scope.scope == "diff" ||
    scope.scope == "ids" ||
    report.inactive_mutants > 0 {
    out.write_string("Only selected mutants were evaluated.\n")
  }
  if report.verification == "empty" || report.verification == "no_viable" {
    out.write_string(
      "No viable mutants verified. Check filters, target and operators. For test-only changes reuse the original source selection.\n",
    )
  }
  if !report.skipped_files.is_empty() {
    out.write_string(
      "Incomplete discovery: \{report.skipped_files.length()} source file(s) skipped.\n",
    )
  }
  if report.quality_exit_code is Some(code) {
    out.write_string("Gate exit \{code} | run \{report.run_id}\n")
  }
  if report.recheck
    is Some(
      { "source_run_id": String(previous), "changed_files": Array(paths), .. },
    ) {
    out.write_string(
      "Rechecking \{previous} | \{paths.length()} changed input(s)\n",
    )
  }
  // A single input can expose several edits to one expression. Keep every
  // location and ID but show the shared witness and replay command once.
  let groups : Map[String, Array[JsonMutation]] = Map([])
  for m in report.mutants {
    guard m.context is Some(_) || report.recheck is Some(_) else { continue }
    let key = if m.witness is Some(w) &&
      w != "none" &&
      m.diagnostic is None &&
      m.context is Some(ctx) &&
      ctx.function is Some(name) {
      Json([m.path, name, m.line.to_string(), m.group, w]).stringify()
    } else {
      m.id
    }
    match groups.get(key) {
      Some(group) => group.push(m)
      None => groups[key] = [m]
    }
  }
  for _, group in groups {
    let m = group[0]
    if m.context is Some(ctx) {
      let name = ctx.function.map(n => " " + n).unwrap_or("")
      let args = ctx.recheck.copy()
      for i, edit in group {
        let snippet = edit.context.unwrap()
        if i > 0 {
          args.append(["--only", edit.id])
        }
        out.write_string(
          "\n\{edit.outcome} \{edit.id} \{edit.path}:\{edit.line}:\{edit.column}\{name} [\{edit.group}]\n",
        )
        out.write_string("  - \{snippet.before}\n  + \{snippet.after}\n")
      }
      if m.witness is Some(value) {
        if value == "none" {
          out.write_string("  Witness: none found within budget\n")
        } else {
          let label = if group.length() > 1 {
            "Shared witness"
          } else {
            "Witness"
          }
          out.write_string("  \{label}: \{short_text(value, 240)}\n")
        }
      }
      if m.witness_skipped is Some(reason) {
        out.write_string("  Witness skipped: \{reason}\n")
      }
      out.write_string(
        "  Recheck: " + args.map(quote_argument).join(" ") + "\n",
      )
    } else if report.recheck is Some(_) {
      out.write_string("\{m.outcome} \{m.id} \{m.path}:\{m.line}:\{m.column}")
      if m.killed_by is Some(kills) && !kills.is_empty() {
        let kill = kills[0]
        out.write_string(
          " by \{kill.filename} [test #\{kill.index}] \{short_text(kill.test_name,120)}",
        )
      }
      out.write_string("\n")
    } else {
      continue
    }
    if m.diagnostic is Some(Object(fields)) {
      let phase = json_field_string(fields, "phase").unwrap_or("unknown")
      let path = json_field_string(fields, "log")
        .map(p => path_join(@path.Path(report_path).dirname().to_string(), p))
        .unwrap_or("not retained")
      out.write_string("  \{phase} (\{m.duration_ms} ms), log: \{path}\n")
    }
  }
  if report.test_synthesis is Some(synthesis) {
    out.write_string(synthesis.describe(report_path))
  }
  let seek_witness = match report.test_synthesis {
    Some(synthesis) =>
      synthesis.skipped.values().any(s => s == "no-distinguishing-input")
    None => report.summary.survived > 0
  }
  if seek_witness && report.options is Some({ "pbt_witness": false, .. }) {
    out.write_string("Add --pbt-witness to look for distinguishing inputs.\n")
  }
  out.write_string("Report: \{report_path}\n")
  out.to_string()
}

///|
async fn emit_json(json : Json) -> Unit {
  @stdio.stdout.write(json.stringify() + "\n")
}

///|
/// JSONL has exactly one terminal event. Only emit final mutant verdicts
/// after amplification, witness analysis and publication have succeeded.
async fn emit_report(
  report : JsonReport,
  path : String,
  config : Config,
) -> Unit {
  if config.format == Text {
    if config.agent {
      @stdio.stdout.write(agent_text(report, path))
      return
    }
    for line in summary_lines(report, config.fail_under) {
      println(line)
    }
    if config.emit_regressions {
      println("  regressions: \{report.regressions.length()} template(s)")
    }
    if report.properties is Some(list) {
      println("  properties: \{list.length()} suggestion(s)")
    }
    if report.test_synthesis is Some(synthesis) {
      @stdio.stdout.write(synthesis.describe(path))
    }
    println("  report:    \{path}")
    if config.json_report is Some(dest) {
      println("  json:      \{dest}")
    }
    return
  }
  if !config.agent && config.format == JsonOutput {
    emit_json(Json(report))
    return
  }
  let rows = if config.agent {
    report.mutants.filter(m => m.outcome == "SURVIVED" || m.outcome == "TIMEOUT")
  } else {
    report.mutants
  }
  let result : Map[String, Json] = {
    "event": "summary",
    "run_id": Json(report.run_id),
    "execution": "completed",
    "verification": Json(report.verification),
    "quality_exit_code": nullable(report.quality_exit_code),
    "module": Json(report.module_path),
    "target": report.target,
    "selection": Json(report.selection),
    "options": nullable(report.options),
    "summary": Json(report.summary),
    "report": Json(path),
    "diagnostics": report.diagnostics,
    "skipped_files": Json(report.skipped_files),
    "recheck": nullable(report.recheck),
  }
  if report.test_synthesis is Some(synthesis) {
    result["test_synthesis"] = Json(synthesis)
  }
  if config.format == JsonLines {
    for row in rows {
      emit_json(
        Json::object({
          "event": "mutant",
          "run_id": Json(report.run_id),
          "mutant": Json(row),
        }),
      )
    }
  } else {
    result["findings"] = Json(rows)
  }
  emit_json(Json::object(result))
}
