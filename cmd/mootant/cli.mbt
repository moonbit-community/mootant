///|
/// Decide how to encode a parse error even if --format follows the bad flag.
fn requested_format(args : Array[String]) -> OutputFormat {
  for i = 1; i + 1 < args.length(); i = i + 1 {
    if args[i] == "--json" && args[i + 1] == "-" {
      return JsonOutput
    }
    if args[i] == "--format" {
      match args[i + 1] {
        "jsonl" => return JsonLines
        "text" => return Text
        _ => return JsonOutput
      }
    }
  }
  Text
}

///|
async fn invocation_id() -> String {
  let temp = @fs.tmpdir(prefix="mootant-run")
  defer @async.protect_from_cancel(() => force_rmdir(temp))
  @path.Path(temp).basename().to_owned()
}

///|
fn cli_message(error : Error) -> String {
  if error is Failure::Failure(message) && message.find(" FAILED: ") is Some(i) {
    return message[i + 9:].to_owned()
  }
  error.to_string()
}

///|
async fn emit_failure(
  format : OutputFormat,
  id : String,
  message : String,
  journal : RunJournal?,
  export_error~ : Bool = false,
) -> Int32 {
  let stage = journal.map(j => j.stage).unwrap_or("arguments")
  let published = journal.map(j => j.published).unwrap_or(false)
  let unverified = journal.map(j => j.unverified).unwrap_or([])
  let manifest = match journal {
    Some(log) if !log.config.list &&
      @fs.exists(path_join(log.dir, log.manifest())) =>
      Some(path_join(log.dir, log.manifest()))
    _ => None
  }
  let detail = journal
    .bind(log => log.evidence.get(""))
    .filter(row => row is { "phase": String(p), .. } && p == stage)
  let raw = match (journal, detail) {
    (Some(log), Some({ "log": String(relative), .. })) =>
      Some(path_join(log.dir, relative))
    _ => None
  }
  let event = Json::object({
    "event": "error",
    "run_id": Json(id),
    "stage": Json(stage),
    "execution": Json(if published { "completed" } else { "failed" }),
    "publication": Json(
      if published {
        "report_published"
      } else {
        "not_published"
      },
    ),
    "exit_code": 2,
    "error": Json(message),
    "unverified": Json(unverified),
    "reason": Json(journal.bind(log => log.reason).unwrap_or(stage + "_failed")),
    "log": nullable(raw),
    "manifest": nullable(manifest),
    "diagnostic": nullable(detail),
  })
  if export_error &&
    journal is Some(log) &&
    !published &&
    log.config.json_report is Some(path) &&
    !is_canonical_export(path, log.dir) {
    write_document(path, event) catch {
      err => stderr_line("Could not export error to \{path}: \{err}")
    }
  }
  if format != Text {
    emit_json(event)
  }
  stderr_line("mootant [\{stage}, \{id}]: \{message}")
  if raw is Some(path) {
    stderr_line("Log: " + path)
  }
  if manifest is Some(path) {
    stderr_line("Diagnostics: " + path)
  }
  if published {
    stderr_line("The canonical report was published before this error.")
  }
  2
}

///|
async fn is_canonical_export(path : String, dir : String) -> Bool {
  let a = @path.Path(path).resolve()
  let b = @path.Path(path_join(dir, "report.json")).resolve()
  if a == b {
    return true
  }
  if @fs.exists(path) && @fs.exists(b.to_string()) {
    return @fs.realpath(path) == @fs.realpath(b.to_string())
  }
  false
}

///|
/// Keep list exports, status and explicit JSON copies from corrupting inputs
/// or replacing one another. A run may export to its own canonical report.
async fn validate_export(config : Config, dir : String) -> Unit {
  guard config.json_report is Some(path) else { return }
  let output = @path.Path(path).resolve()
  let reserved = [
    "last-run.json", ".mootant.lock", ".gitignore", ".mootant-generated.json",
  ]
  let name = output.basename().to_owned()
  guard !is_fingerprint_file(name) &&
    !reserved.contains(name) &&
    !(config.list && is_canonical_export(path, dir)) &&
    config.in_diff.map(p => @path.Path(p).resolve() != output).unwrap_or(true) &&
    config.from_report
    .map(p => @path.Path(p).resolve() != output)
    .unwrap_or(true) else {
    fail("conflicting --json destination: " + path)
  }
  guard output_kind(path) is (Regular | Unknown) else {
    fail("expected a regular --json file: " + path)
  }
}

///|
async fn execute_with_config(config : Config) -> Int32 {
  let id = invocation_id()
  let root = @fs.realpath(config.dir) catch {
    err =>
      return emit_failure(
        config.format,
        id,
        cli_message(err),
        Some(RunJournal::new(id, "", config)),
      )
  }
  let dir = config.output_dir.unwrap_or(path_join(root, ".mootant"))
  let log = RunJournal::new(id, dir, config)
  let lock = try {
    ensure_moonbit_module(root)
    if config.list {
      None
    } else {
      Some(open_output(dir, config.output_dir is None))
    }
  } catch {
    err => return emit_failure(config.format, id, cli_message(err), Some(log))
  }
  defer (if lock is Some(file) { file.close() })
  let mut export_error = false
  try {
    validate_export(config, dir)
    export_error = true
    if config.rerun_survivors && config.from_report is None {
      let status = path_join(dir, "last-run.json")
      if @fs.exists(status) {
        guard @json.parse(@fs.read_file(status).text())
          is { "state": "completed", "run_id": String(source), .. } else {
          fail(
            "last run was not completed. Choose a known completed report with --from-report",
          )
        }
        log.expected_prior = Some(source)
      }
    }
    if !config.list {
      log.save("running", None, None)
    }
    if config.format == JsonLines {
      emit_json(
        Json::object({
          "event": "start",
          "run_id": Json(id),
          "module": Json(root),
        }),
      )
    }
    if config.list || (config.format == Text && !config.agent) {
      run_cli(root, log)
    } else {
      @async.with_task_group(group => {
        group.spawn_bg(no_wait=true, () => {
          let start = @async.now()
          while true {
            @async.sleep(15000)
            let elapsed = (@async.now() - start) / 1000L
            let fraction = if log.selected > 0 && log.stage == "classification" {
              " \{log.processed}/\{log.selected}"
            } else {
              ""
            }
            stderr_line(
              "mootant [\{log.id}] \{log.stage}\{fraction} (\{elapsed}s elapsed)",
            )
          }
        })
        run_cli(root, log)
      })
    }
  } catch {
    error => {
      let message = cli_message(error)
      if log.reason is None || log.published {
        log.reason = Some(log.stage + "_failed")
      }
      if !config.list {
        log.save("failed", Some(2), Some(message)) catch {
          err =>
            stderr_line("Could not persist failure status for \{id}: \{err}")
        }
      }
      emit_failure(config.format, id, message, Some(log), export_error~)
    }
  }
}

///|
async fn main {
  let args = @env.args()
  let exit_code = try {
    let config = parse_args(args)
    execute_with_config(config)
  } catch {
    error =>
      emit_failure(
        requested_format(args),
        invocation_id(),
        cli_message(error),
        None,
      )
  }
  @env.exit(exit_code)
}
