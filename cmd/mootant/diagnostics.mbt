///|
/// One journal per invocation. Never use a prior completed report to infer
/// whether this invocation finished. The lock covers the canonical output
/// directory until the last status update, including error handling.
priv struct RunJournal {
  id : String
  dir : String
  config : Config
  mut stage : String
  mut expected_prior : String?
  mut selected : Int32
  mut processed : Int32
  mut published : Bool
  mut quality : Int32?
  mut remaining : Int32
  mut sequence : Int32
  commands : Array[Json]
  attempts : Map[String, Int32]
  evidence : Map[String, Json]
  mut unverified : Array[String]
  mut reason : String?
}

///|
fn RunJournal::new(id : String, dir : String, config : Config) -> RunJournal {
  {
    id,
    dir,
    config,
    expected_prior: None,
    selected: 0,
    processed: 0,
    stage: "setup",
    published: false,
    quality: None,
    remaining: 67108864,
    sequence: 0,
    commands: [],
    attempts: Map([]),
    evidence: Map([]),
    unverified: [],
    reason: None,
  }
}

///|
fn RunJournal::relative_dir(self : RunJournal) -> String {
  "runs/" + self.id
}

///|
fn RunJournal::manifest(self : RunJournal) -> String {
  self.relative_dir() + "/manifest.json"
}

///|
fn RunJournal::has_diagnostics(self : RunJournal) -> Bool {
  self.config.retain_logs || !self.commands.is_empty()
}

///|
fn RunJournal::diagnostics(self : RunJournal) -> Json {
  if self.has_diagnostics() {
    Json::object({ "version": 1, "manifest": Json(self.manifest()) })
  } else {
    Json::null()
  }
}

///|
async fn ensure_directory(dir : String) -> Unit {
  @fs.mkdir(dir, recursive=true, allow_exist=true, permission=0o700)
  guard output_kind(dir) is Directory else {
    fail("expected a real output directory: \{dir}")
  }
}

///|
async fn open_output(dir : String, default_dir : Bool) -> @fs.File {
  ensure_directory(dir)
  let lock_path = path_join(dir, ".mootant.lock")
  guard output_kind(lock_path) is (Regular | Unknown) else {
    fail("invalid lock path: \{lock_path}")
  }
  let lock = @fs.open(
    lock_path,
    mode=ReadWrite,
    create_mode=OpenOrCreate,
    permission=0o600,
  )
  errdefer lock.close()
  guard lock.try_lock(Exclusive) else {
    fail("another run is writing \{dir}, use a separate --output-dir")
  }
  let status = path_join(dir, "last-run.json")
  if !(output_kind(status) is Unknown) {
    guard output_kind(status) is Regular &&
      (@json.parse(@fs.read_file(status).text()) catch { _ => Json::null() })
      is { "version": 1, "run_id": String(_), "state": String(_), .. } else {
      fail(
        "refusing to overwrite unrecognized file: " +
        status +
        ". Choose a new --output-dir",
      )
    }
  }
  if default_dir && output_kind(path_join(dir, ".gitignore")) is Unknown {
    @fs.write_file(path_join(dir, ".gitignore"), "*\n", create_mode=CreateNew)
  }
  lock
}

///|
async fn RunJournal::ensure_run_dir(self : RunJournal) -> Unit {
  ensure_directory(path_join(self.dir, "runs"))
  ensure_directory(path_join(self.dir, self.relative_dir()))
}

///|
async fn RunJournal::save(
  self : RunJournal,
  state : String,
  code : Int32?,
  error : String?,
) -> Unit {
  let execution = if self.published { "completed" } else { state }
  let diagnostics = if state == "failed" {
    Json::object({ "version": 1, "manifest": Json(self.manifest()) })
  } else {
    self.diagnostics()
  }
  let status = Json::object({
    "version": 1,
    "run_id": Json(self.id),
    "state": Json(state),
    "execution": Json(execution),
    "stage": Json(self.stage),
    "quality_exit_code": nullable(self.quality),
    "process_exit_code": nullable(code),
    "report": nullable(if self.published { Some("report.json") } else { None }),
    "unverified": Json(self.unverified),
    "reason": nullable(self.reason),
    "error": nullable(error),
    "diagnostics": diagnostics,
  })
  if self.has_diagnostics() || state == "failed" {
    self.ensure_run_dir()
    guard status is Object(fields) else { fail("invalid status") }
    let manifest = fields.copy()
    manifest["commands"] = @json.to_json(self.commands)
    replace_output(
      path_join(self.dir, self.manifest()),
      Json::object(manifest).stringify(indent=2) + "\n",
    )
  }
  replace_output(
    path_join(self.dir, "last-run.json"),
    status.stringify(indent=2) + "\n",
  )
}

///|
/// Keep raw command output separate from the original oracle input. Reserve
/// the shared byte budget before suspending, even with multiple workers.
async fn RunJournal::capture(
  self : RunJournal,
  source : String,
  phase : String,
  id : String?,
  executable : String,
  args : Array[String],
  outcome : String,
  duration : Int64,
  timeout_ms : Int32?,
) -> Unit {
  let failure = outcome != "success"
  let key = phase + "/" + id.unwrap_or("")
  let attempt = self.attempts.get(key).unwrap_or(0) + 1
  self.attempts[key] = attempt
  if !self.config.retain_logs {
    guard failure else { return }
    // Ordinary attributed kills and falsified witness properties are expected.
    if outcome == "failure" &&
      (
        phase == "mutant-test" ||
        phase == "direct-test" ||
        phase == "witness-test" ||
        phase == "synthesis-mutant-test" ||
        phase == "amplify-test"
      ) {
      return
    }
  }
  self.sequence += 1
  let seq = self.sequence
  let size = @fs.file_size(source) catch { _ => -1L }
  let limit = if self.remaining < 1048576 { self.remaining } else { 1048576 }
  let count = if size < 0L {
    0
  } else if size > limit.to_int64() {
    limit
  } else {
    size.to_int()
  }
  self.remaining -= count
  let truncated = if size < 0L {
    "unavailable"
  } else if size <= count.to_int64() {
    "none"
  } else if limit < 1048576 {
    "run-limit"
  } else {
    "per-command-limit"
  }
  let relative = self.relative_dir() + "/logs/\{seq}.log"
  let log_path = if size >= 0L && (count > 0 || size == 0L) {
    self.ensure_run_dir()
    ensure_directory(path_join(self.dir, self.relative_dir() + "/logs"))
    let file = @fs.open(source, mode=ReadOnly)
    defer file.close()
    let buf = @buffer.Buffer()
    while buf.length() < count {
      guard file.read_some(max_len=count - buf.length()) is Some(part) &&
        !part.is_empty() else {
        fail("command log changed while retaining \{source}")
      }
      buf.write_bytesview(part)
    }
    @fs.write_file(
      path_join(self.dir, relative),
      buf.to_bytes(),
      permission=0o600,
      create_mode=CreateNew,
    )
    Some(relative)
  } else {
    None
  }
  let record = Json::object({
    "command_id": Json(seq),
    "phase": Json(phase),
    "attempt": Json(attempt),
    "mutant_id": nullable(id),
    "executable": Json(executable),
    "args": Json(args),
    "outcome": Json(outcome),
    "duration_ms": Json(duration),
    "timeout_ms": nullable(timeout_ms),
    "log": nullable(log_path),
    "original_bytes": if size < 0L {
      Json::null()
    } else {
      Json(size)
    },
    "retained_bytes": Json(count),
    "truncation": Json(truncated),
  })
  self.commands.push(record)
  if failure &&
    (
      outcome == "timeout" ||
      (phase != "witness-test" && phase != "synthesis-mutant-test")
    ) {
    self.evidence[id.unwrap_or("")] = record
  }
}

///|
async fn capture_command(
  journal : RunJournal?,
  root : String,
  phase : String,
  id : String?,
  executable : String,
  args : Array[String],
  result : CommandResult,
  started : Int64,
  timeout_ms : Int32,
) -> Unit {
  guard journal is Some(log) else { return }
  let outcome = match result {
    CommandSuccess => "success"
    CommandFailure => "failure"
    CommandTimeout => "timeout"
  }
  log.capture(
    root + "-moon-output.log",
    phase,
    id,
    executable,
    args,
    outcome,
    @async.now() - started,
    Some(timeout_ms),
  )
}

///|
async fn stderr_line(message : String) -> Unit {
  @stdio.stderr.write(message + "\n")
}

///|
async fn progress(journal : RunJournal?, message : String) -> Unit {
  if journal is Some(log) && (log.config.format != Text || log.config.agent) {
    stderr_line(message)
  } else {
    @stdio.stdout.write(message + "\n")
  }
}

///|
async fn enter_stage(journal : RunJournal?, stage : String) -> Unit {
  guard journal is Some(log) else { return }
  log.stage = stage
  log.save("running", None, None)
  if log.config.format == JsonLines {
    @stdio.stdout.write(
      Json::object({
        "event": "phase",
        "run_id": Json(log.id),
        "phase": Json(stage),
      }).stringify() +
      "\n",
    )
  }
}
