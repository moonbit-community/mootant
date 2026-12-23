///|
/// Direct execution of freshly compiled MoonBit test binaries inside a frozen
/// Schemata workspace.
///
/// Instead of paying `moon test` startup and build-graph stat overhead (~50ms)
/// on every mutant, `prepare_schemata` captures the exact test commands emitted
/// by the ID=0 `moon test -v` run, verifies them against `Total tests: N` in an
/// ID=0 dry-check, and then runs the compiled binaries directly while switching
/// `MOOTANT_MUTANT_ID`. Any protocol mismatch or unsupported layout falls back
/// silently to `moon test`.

///|
let direct_result_begin : String = "----- BEGIN MOON TEST RESULT -----"

///|
let direct_result_end : String = "----- END MOON TEST RESULT -----"

///|
fn direct_runner_enabled() -> Bool {
  @env.get_env_var("MOOTANT_NO_DIRECT_RUNNER") != Some("1")
}

///|
struct DirectTestCommand {
  executable : String
  args : Array[String]
  pkg_name : String
  test_names : Map[String, String]
  expected_tests : Int32
}

///|
struct DirectTestPlan {
  commands : Array[DirectTestCommand]
  expected_total : Int32
}

///|
fn test_name_key(filename : String, index : Int32) -> String {
  "\{filename}\u{1}\{index}"
}

///|
/// Count total tests encoded by a MoonBit test-driver range argument such as
/// `math_test.mbt:0-5` or `lib_test.mbt:0-13/README.mbt.md:0-1` or `a.mbt:0-2,4-6`.
fn count_test_ranges(spec : String) -> Int32? {
  if spec == "" {
    return None
  }
  let mut total = 0
  for part_view in spec.split("/") {
    let part = part_view.to_owned()
    guard part != "" else { return None }
    guard part.rev_find(":") is Some(colon) else { return None }
    guard colon > 0 && colon + 1 < part.length() else { return None }
    let ranges = part[colon + 1:].to_owned()
    for range_view in ranges.split(",") {
      let range = range_view.to_owned()
      guard range.find("-") is Some(dash) else { return None }
      let start_s = range[:dash].to_owned()
      let end_s = range[dash + 1:].to_owned()
      let start = @string.parse_int(start_s) catch { _ => return None }
      let end = @string.parse_int(end_s) catch { _ => return None }
      guard start >= 0 && end > start else { return None }
      total = total + (end - start)
    }
  }
  if total > 0 {
    Some(total)
  } else {
    None
  }
}

///|
/// Parse `_build/<target>/<profile>/test/[<pkg_dir>/]<name>.<kind>_test.<ext>`
/// into `(normalized_rel_artifact, pkg_dir, info_json_rel_path)`.
fn parse_test_artifact_path(raw : String) -> (String, String, String)? {
  let norm = raw.replace_all(old="\\", new="/")
  let rel = if norm.has_prefix("./") { norm[2:].to_owned() } else { norm }
  if !rel.has_prefix("_build/") {
    return None
  }
  guard rel.find("/test/") is Some(test_pos) else { return None }
  let after_test = rel[test_pos + 6:].to_owned()
  guard after_test != "" else { return None }
  let (pkg_dir, basename) = match after_test.rev_find("/") {
    Some(slash) =>
      (after_test[:slash].to_owned(), after_test[slash + 1:].to_owned())
    None => (".", after_test)
  }
  let info_filename = if basename.contains(".blackbox_test.") {
    "__blackbox_test_info.json"
  } else if basename.contains(".whitebox_test.") {
    "__whitebox_test_info.json"
  } else if basename.contains(".internal_test.") {
    "__internal_test_info.json"
  } else {
    return None
  }
  let artifact_dir = match rel.rev_find("/") {
    Some(slash) => rel[:slash].to_owned()
    None => return None
  }
  Some((rel, pkg_dir, "\{artifact_dir}/\{info_filename}"))
}

///|
/// Parse all `Total tests: N, passed: P, failed: F.` lines from `moon test -v`.
/// Returns `Some(total)` only when every summary line reports zero failures.
fn parse_total_tests_from_verbose_log(log : String) -> Int32? {
  let mut total = 0
  let mut seen = false
  for raw_line in log.split("\n") {
    let line = raw_line.trim().to_owned()
    if !line.has_prefix("Total tests: ") {
      continue
    }
    let rest = line[13:].to_owned()
    guard rest.find(", passed: ") is Some(passed_pos) else { return None }
    let n_str = rest[:passed_pos].to_owned()
    let after_passed = rest[passed_pos + 10:].to_owned()
    guard after_passed.find(", failed: ") is Some(failed_pos) else {
      return None
    }
    let p_str = after_passed[:failed_pos].to_owned()
    let after_failed = after_passed[failed_pos + 10:].to_owned()
    guard after_failed.find(".") is Some(dot_pos) else { return None }
    let f_str = after_failed[:dot_pos].to_owned()
    let n = @string.parse_int(n_str) catch { _ => return None }
    let p = @string.parse_int(p_str) catch { _ => return None }
    let f = @string.parse_int(f_str) catch { _ => return None }
    if f != 0 || p != n || n < 0 {
      return None
    }
    total = total + n
    seen = true
  }
  if seen && total > 0 {
    Some(total)
  } else {
    None
  }
}

///|
fn parse_test_info_names(json_text : String) -> Map[String, String] {
  let names : Map[String, String] = Map([])
  let parsed = @json.parse(json_text) catch { _ => return names }
  guard parsed is Object(root) else { return names }
  guard root.get("tests") is Some(Object(files)) else { return names }
  for pair in files {
    let filename = pair.0
    guard pair.1 is Array(entries) else { continue }
    for entry in entries {
      guard entry is Object(fields) else { continue }
      let index = match fields.get("index") {
        Some(Number(n, ..)) => n.to_int()
        Some(String(s)) => @string.parse_int(s) catch { _ => continue }
        _ => continue
      }
      let name = match fields.get("name") {
        Some(String(s)) => s
        _ => ""
      }
      names[test_name_key(filename, index)] = name
    }
  }
  names
}

///|
fn is_moonrun_executable(token : String) -> Bool {
  let norm = token.replace_all(old="\\", new="/")
  let base = match norm.rev_find("/") {
    Some(slash) => norm[slash + 1:].to_owned()
    None => norm
  }
  base == "moonrun" || base == "moonrun.exe"
}

///|
/// Locate the artifact and test ranges in the three driver protocols.
/// A native artifact is argv[0]. Node and moonrun receive it as an argument.
fn driver_arguments(tokens : Array[String]) -> (Int32, String)? {
  let n = tokens.length()
  guard n >= 2 else { return None }
  if n == 2 {
    return Some((0, tokens[1]))
  }
  if is_moonrun_executable(tokens[0]) {
    let mut ranges = None
    let mut artifact = None
    for i in 1..<n {
      let arg = tokens[i]
      if arg.has_prefix("--test-args=") {
        if ranges is Some(_) {
          return None
        }
        ranges = Some(arg[12:].to_owned())
      } else if arg.has_suffix(".wasm") {
        if artifact is Some(_) {
          return None
        }
        artifact = Some(i)
      }
    }
    guard artifact is Some(index) && ranges is Some(spec) else { return None }
    return Some((index, spec))
  }
  if tokens[n - 2].has_suffix(".js") {
    Some((n - 2, tokens[n - 1]))
  } else {
    None
  }
}

///|
/// Resolve the one artifact path against the shared build root. Other argv
/// entries keep their order and are evaluated in the worker's own directory.
async fn parse_direct_command_line(
  line : String,
  build_root : String,
  module_name : String,
) -> DirectTestCommand? {
  guard split_args(line) is Some(tokens) &&
    driver_arguments(tokens) is Some((index, spec)) &&
    count_test_ranges(spec) is Some(expected_tests) &&
    parse_test_artifact_path(tokens[index]) is Some((rel, dir, info)) else {
    return None
  }
  let artifact = path_join(build_root, rel)
  guard @fs.exists(artifact) else { return None }
  tokens[index] = artifact
  let metadata = @fs.read_file(path_join(build_root, info)).text() catch {
    _ => ""
  }
  Some({
    executable: tokens[0],
    args: tokens[1:].to_owned(),
    pkg_name: if dir == "." {
      module_name
    } else {
      "\{module_name}/\{dir}"
    },
    test_names: parse_test_info_names(metadata),
    expected_tests,
  })
}

///|
/// Parse the structured `----- BEGIN MOON TEST RESULT -----` blocks emitted by
/// a MoonBit generated test driver binary. Returns `(completed_results, kills)`.
fn parse_direct_test_output(
  output : String,
  pkg_name : String,
  test_names : Map[String, String],
) -> (Int32, Array[Kill]) {
  let kills : Array[Kill] = []
  let mut completed = 0
  let mut inside_block = false
  let block_buf = StringBuilder()
  for raw_line in output.split("\n") {
    let line = raw_line.trim().to_owned()
    if line == direct_result_begin {
      inside_block = true
      block_buf.reset()
      continue
    }
    if line == direct_result_end {
      if inside_block {
        inside_block = false
        let payload = block_buf.to_string().trim().to_owned()
        let parsed = @json.parse(payload) catch { _ => continue }
        guard parsed is Object(fields) else { continue }
        guard fields.get("type") is Some(String(kind_str)) else { continue }
        if kind_str != "result" {
          continue
        }
        completed = completed + 1
        guard fields.get("file") is Some(String(filename)) else { continue }
        let index = match fields.get("index") {
          Some(Number(n, ..)) => n.to_int()
          Some(String(s)) => @string.parse_int(s) catch { _ => 0 }
          _ => 0
        }
        let message = match fields.get("message") {
          Some(String(s)) => s
          _ => ""
        }
        if message != "" {
          let test_name = test_names
            .get(test_name_key(filename, index))
            .unwrap_or("")
          let kind = test_kind(filename, test_name, message)
          let counterexample = match kind {
            Property => parse_counterexample(message)
            _ => None
          }
          kills.push({
            pkg: pkg_name,
            filename,
            index,
            test_name,
            kind,
            counterexample,
          })
        }
      }
      continue
    }
    if inside_block {
      block_buf.write_string(line)
      block_buf.write_char('\n')
    }
  }
  (completed, kills)
}

///|
/// Execute a verified `DirectTestPlan` in `workspace` with `extra_env` (e.g.
/// `MOOTANT_MUTANT_ID=k`). Returns `(outcome, kills, completed_results)`.
/// When `outcome == Killed` and `kills is None`, the caller treats it as an
/// unattributed crash and re-verifies in the pristine single-mutant pool.
async fn run_direct_test_plan(
  workspace : String,
  direct_plan : DirectTestPlan,
  packages : Array[String]?,
  timeout_ms : Int32,
  timeout_command : String?,
  extra_env~ : Map[String, String] = Map([]),
  journal~ : RunJournal? = None,
  mutant_id~ : String? = None,
) -> (Outcome, Array[Kill]?, Int32) {
  let selected_cmds : Array[DirectTestCommand] = match packages {
    Some(allowed) => {
      let allowed_set : Map[String, Bool] = Map([])
      for name in allowed {
        allowed_set[name] = true
      }
      direct_plan.commands.filter(cmd => allowed_set.contains(cmd.pkg_name))
    }
    None => direct_plan.commands
  }
  let all_kills : Array[Kill] = []
  let mut total_completed = 0
  let started = @async.now()
  let mut capture_ms = 0L
  for cmd in selected_cmds {
    let elapsed = (@async.now() - started - capture_ms).to_int()
    let remaining = timeout_ms - elapsed
    if remaining <= 0 {
      return (Timeout, None, total_completed)
    }
    let command_started = @async.now()
    let status = run_supervised_command(
      workspace,
      cmd.executable,
      cmd.args,
      remaining,
      timeout_command,
      extra_env~,
    )
    let capturing = @async.now()
    capture_command(
      journal,
      workspace,
      if mutant_id is Some(_) {
        "direct-test"
      } else {
        "direct-sanity"
      },
      mutant_id,
      cmd.executable,
      cmd.args,
      status,
      command_started,
      remaining,
    )
    capture_ms += @async.now() - capturing
    if status == CommandTimeout {
      return (Timeout, None, total_completed)
    }
    let output = read_moon_output(workspace).unwrap_or("")
    let (completed, cmd_kills) = parse_direct_test_output(
      output,
      cmd.pkg_name,
      cmd.test_names,
    )
    total_completed = total_completed + completed
    for kill in cmd_kills {
      all_kills.push(kill)
    }
    if status == CommandFailure && cmd_kills.is_empty() {
      // Unattributed crash (e.g., SIGSEGV / abort / stack overflow).
      return (Killed, None, total_completed)
    }
    if status == CommandSuccess &&
      cmd_kills.is_empty() &&
      completed != cmd.expected_tests {
      // Truncated / early-exited driver output: force single-mutant verification.
      return (Killed, None, total_completed)
    }
  }
  if all_kills.is_empty() {
    (Survived, None, total_completed)
  } else {
    (Killed, Some(all_kills), total_completed)
  }
}

///|
/// Build a `DirectTestPlan` from the ID=0 `moon test -v` log and run the ID=0
/// accounting guard: every command must pass with 0 kills and report the exact
/// `Total tests: N` count. Returns `None` on any mismatch so execution falls
/// back cleanly to `moon test`.
async fn build_and_verify_direct_plan(
  warm_worker : String,
  schemata_ref : String,
  warm_manifest : WorkspaceManifest,
  verbose_log : String,
  test_timeout_ms : Int32,
  timeout_command : String?,
  journal~ : RunJournal? = None,
) -> DirectTestPlan? {
  if !direct_runner_enabled() {
    return None
  }
  guard parse_total_tests_from_verbose_log(verbose_log) is Some(expected_total) else {
    return None
  }
  guard module_name_of(warm_worker) is Some(module_name) else { return None }
  let commands : Array[DirectTestCommand] = []
  let mut sum_expected = 0
  for raw_line in verbose_log.split("\n") {
    let line = raw_line.trim().to_owned()
    if !line.contains("_build/") {
      continue
    }
    match parse_direct_command_line(line, warm_worker, module_name) {
      Some(cmd) => {
        sum_expected = sum_expected + cmd.expected_tests
        commands.push(cmd)
      }
      None => ()
    }
  }
  if commands.is_empty() || sum_expected != expected_total {
    return None
  }
  let candidate : DirectTestPlan = { commands, expected_total, }
  // ID=0 verification guard: prove the parsed direct commands pass with zero
  // failures and account for every single test reported by `moon test -v`.
  let (outcome, kills, completed) = run_direct_test_plan(
    warm_worker,
    candidate,
    None,
    test_timeout_ms * 2,
    timeout_command,
    journal~,
  )
  sweep_workspace(warm_worker, schemata_ref, warm_manifest) catch {
    _ => {
      // Discard the plan together with the invalidated warm binaries.
      ignore(rebuild_workspace(warm_worker, schemata_ref))
      return None
    }
  }
  if outcome != Survived || kills is Some(_) || completed != expected_total {
    return None
  }
  Some(candidate)
}
