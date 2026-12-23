///|
/// Mutant Schemata engine: packs eligible mutants per package into a single
/// source tree controlled by `MOOTANT_MUTANT_ID`, filters out UNVIABLE or
/// schemata-incompatible mutants with fast `moon check` diagnostics/bisection,
/// then compiles once per worker and classifies each mutant by switching the
/// environment variable. Any excluded or incompatible mutant falls back to the
/// single-mutant pool so verdicts remain identical to `--no-schemata`.

///|
let schemata_env_var : String = "MOOTANT_MUTANT_ID"

///|
let schemata_tag_prefix : String = "// mootant-mutant:"

///|
fn pick_unused_alias(used : Array[(String, String?)], base : String) -> String {
  let taken : Map[String, Bool] = Map([])
  for entry in used {
    taken[pkg_import_alias(entry.0, entry.1)] = true
  }
  if !taken.contains(base) {
    return base
  }
  for suffix in 1..<=64 {
    let candidate = "\{base}_\{suffix}"
    if !taken.contains(candidate) {
      return candidate
    }
  }
  "\{base}_fallback"
}

///|
fn pkg_env_alias(entries : Array[(String, String?)]) -> String? {
  import_alias_for(entries, "moonbitlang/core/env")
}

///|
/// Resolve `moonbitlang/core/env` in source scope, mirroring the conditional
/// safety checks used for QuickCheck in `witness.mbt`.
fn pkg_text_env_resolution(
  text : String,
  target~ : String? = None,
) -> (Bool, String?) {
  resolve_binding(
    @moon_config.parse_moon_pkg(text),
    "moonbitlang/core/env",
    None,
    "source",
    target~,
  )
}

///|
enum SchemataEnvImport {
  ExistingEnvAlias(String)
  NewEnvImport(env_alias~ : String, path~ : String, text~ : String)
}

///|
/// Resolve `env` in the package's source scope, or plan the manifest edit that
/// would make it available. Admission checks the proposed edge before use.
async fn plan_env_import(
  workspace : String,
  pkg_dir : String,
  target~ : String? = None,
) -> SchemataEnvImport? {
  let rel_text = path_join(pkg_dir, "moon.pkg")
  let rel_json = path_join(pkg_dir, "moon.pkg.json")
  let text_pkg = path_join(workspace, rel_text)
  let json_pkg = path_join(workspace, rel_json)
  if @fs.exists(text_pkg) {
    let text = @fs.read_file(text_pkg).text() catch { _ => return None }
    let parsed = @moon_config.parse_moon_pkg(text)
    if !parsed.diagnostics.errors.is_empty() {
      return None
    }
    let (present_or_ambiguous, existing_alias) = resolve_binding(
      parsed,
      "moonbitlang/core/env",
      None,
      "source",
      target~,
    )
    if present_or_ambiguous {
      return existing_alias.map(alias_ => ExistingEnvAlias(alias_))
    }
    let effective = pkg_text_import_entries(text, "source")
    let alias_ = pick_unused_alias(effective, "mootant_env")
    let legacy = legacy_source_list(parsed) catch { _ => return None }
    let updated = if legacy is Some(value) {
      guard legacy_insert_position(text, value) is Some(start) else {
        return None
      }

      text[:start + 1].to_owned() +
      "\n  { \"path\": \"moonbitlang/core/env\", \"alias\": \"\{alias_}\" }," +
      text[start + 1:].to_owned()
    } else {
      "\{text}\nimport {\n  \"moonbitlang/core/env\" @\{alias_},\n}\n"
    }
    return pkg_text_env_resolution(updated, target~).1.map(resolved => {
      NewEnvImport(env_alias=resolved, path=rel_text, text=updated)
    })
  }
  if @fs.exists(json_pkg) {
    let text = @fs.read_file(json_pkg).text() catch { _ => return None }
    let json = @json.parse(text) catch { _ => return None }
    guard json is Object(fields) else { return None }
    let entries = match fields.get("import") {
      Some(Array(entries)) => entries
      Some(_) => return None
      None => []
    }
    let effective = pkg_last_path_entries(
      pkg_json_import_entries(text, "import"),
    )
    if pkg_env_alias(effective) is Some(existing) {
      return Some(ExistingEnvAlias(existing))
    }
    let alias_ = pick_unused_alias(effective, "mootant_env")
    let updated = entries.copy()
    let item : Map[String, Json] = Map([])
    item["path"] = Json::string("moonbitlang/core/env")
    item["alias"] = Json::string(alias_)
    updated.push(Json::object(item))
    fields["import"] = Json::array(updated)
    return Some(
      NewEnvImport(
        env_alias=alias_,
        path=rel_json,
        text=json.stringify(indent=2),
      ),
    )
  }
  None
}

///|
fn schemata_runtime_source(
  env_alias : String,
  active_fn : String,
  cache_var : String,
  parse_fn : String,
) -> String {
  (
    $|///|
    $|priv struct MootantSchemataCacheCell {
    $|  mut val : Int
    $|}
    $|
    $|///|
    $|let \{cache_var} : MootantSchemataCacheCell = { val: -1 }
    $|
    $|///|
    $|fn \{parse_fn}(text : String) -> Int {
    $|  let mut acc = 0
    $|  if text.length() == 0 {
    $|    return 0
    $|  }
    $|  let mut i = 0
    $|  while i < text.length() {
    $|    let code = text.code_unit_at(i).to_int()
    $|    if code < 48 || code > 57 {
    $|      return 0
    $|    }
    $|    acc = acc * 10 + (code - 48)
    $|    i = i + 1
    $|  }
    $|  acc
    $|}
    $|
    $|///|
    $|fn \{active_fn}() -> Int {
    $|  let cached = \{cache_var}.val
    $|  if cached >= 0 {
    $|    return cached
    $|  }
    $|  let id = match @\{env_alias}.get_env_var("\{schemata_env_var}") {
    $|    Some(value) => \{parse_fn}(value)
    $|    None => 0
    $|  }
    $|  \{cache_var}.val = id
    $|  id
    $|}
    $|
  )
}

///|
async fn choose_schemata_runtime_file(
  workspace : String,
  pkg_dir : String,
) -> String? {
  let dir = if pkg_dir == "." {
    workspace
  } else {
    path_join(workspace, pkg_dir)
  }
  let base = "__mootant_schemata_rt.mbt"
  if !@fs.exists(path_join(dir, base)) {
    return Some(path_join(pkg_dir, base))
  }
  for suffix in 1..<=64 {
    let name = "__mootant_schemata_rt_\{suffix}.mbt"
    if !@fs.exists(path_join(dir, name)) {
      return Some(path_join(pkg_dir, name))
    }
  }
  None
}

///|
/// Parse mutant IDs directly named in `moon check` diagnostics, both via the
/// inline `// mootant-mutant:<id>` comment echoed on failing source lines and
/// via `[ <path>:<line>:<col> ]` error headers mapped against `file_line_map`.
fn parse_check_culprits(
  log : String,
  workspace : String,
  file_line_map : Map[String, Map[Int32, Int32]],
) -> (Array[Int32], Array[String]) {
  let seen_ids : Map[Int32, Bool] = Map([])
  let culprits : Array[Int32] = []
  let seen_files : Map[String, Bool] = Map([])
  let files : Array[String] = []
  let normalized_ws = workspace.replace_all(old="\\", new="/")
  for raw_line in log.split("\n") {
    let line = raw_line.to_owned()
    // 1. Direct `// mootant-mutant:<id>` tag echoed by moonc diagnostics.
    match line.find(schemata_tag_prefix) {
      Some(pos) => {
        let rest = line[pos + schemata_tag_prefix.length():].to_owned()
        let digits = StringBuilder()
        let mut i = 0
        while i < rest.length() {
          let ch = rest.code_unit_at(i).to_int()
          if ch >= 48 && ch <= 57 {
            digits.write_char(ch.unsafe_to_char())
          } else {
            break
          }
          i = i + 1
        }
        let digit_str = digits.to_string()
        if digit_str != "" {
          let id = @string.parse_int(digit_str) catch { _ => 0 }
          if id > 0 && !seen_ids.contains(id) {
            seen_ids[id] = true
            culprits.push(id)
          }
        }
      }
      None => ()
    }
    // 2. Diagnostic header `╭─[ /abs/path/file.mbt:LINE:COL ]` (or `[ path:LINE:COL ]`).
    match line.find("[ ") {
      Some(open) => {
        let after = line[open + 2:].to_owned()
        match after.find(" ]") {
          Some(close) => {
            let loc_str = after[:close]
              .to_owned()
              .replace_all(old="\\", new="/")
            // Strip `:col` then `:line` from the right so Windows drive colons survive.
            match loc_str.rev_find(":") {
              Some(col_colon) => {
                let without_col = loc_str[:col_colon].to_owned()
                match without_col.rev_find(":") {
                  Some(line_colon) => {
                    let raw_path = without_col[:line_colon].to_owned()
                    let line_str = without_col[line_colon + 1:].to_owned()
                    let line_num = @string.parse_int(line_str) catch { _ => 0 }
                    let rel = if raw_path.has_prefix(normalized_ws + "/") {
                      raw_path[normalized_ws.length() + 1:].to_owned()
                    } else {
                      raw_path
                    }
                    if file_line_map.contains(rel) {
                      if !seen_files.contains(rel) {
                        seen_files[rel] = true
                        files.push(rel)
                      }
                      if line_num > 0 {
                        match file_line_map.get(rel) {
                          Some(lines) =>
                            match lines.get(line_num) {
                              Some(id) =>
                                if !seen_ids.contains(id) {
                                  seen_ids[id] = true
                                  culprits.push(id)
                                }
                              None => ()
                            }
                          None => ()
                        }
                      }
                    }
                  }
                  None => ()
                }
              }
              None => ()
            }
          }
          None => ()
        }
      }
      None => ()
    }
  }
  (culprits, files)
}

///|
struct SchemataFileState {
  path : String
  pkg_dir : String
  original_source : String
  mut active_entries : Array[SchemataEntry]
}

///|
struct SchemataPkgRuntime {
  rt_rel_path : String
  active_fn : String
  import_manifest : String?
}

///|
struct SchemataPlan {
  /// Schemata entries verified by `moon check` and ready for env-switched runs.
  ready : Array[SchemataEntry]
  /// Pre-built schemata workspace directory (clean sources + runtime).
  schemata_ref : String
  /// Optional pre-warmed worker-0 workspace that already ran the ID=0 sanity check.
  warm_worker : String?
  /// Optional ID=0-verified direct test binary plan (bypasses `moon test` startup).
  direct_plan : DirectTestPlan?
}

///|
async fn restore_file_from_ref(
  workspace : String,
  reference : String,
  rel_path : String,
) -> Unit {
  let src = path_join(reference, rel_path)
  let dst = path_join(workspace, rel_path)
  let bytes = @fs.read_file(src).binary()
  @fs.write_file(dst, bytes)
}

///|
/// Stage one import in the temporary workspace and ask Moon to solve the
/// selected build graph before adding generated code. Roll back only this
/// manifest on failure, leaving previously admitted packages intact.
async fn admit_schemata_manifest(
  workspace : String,
  reference : String,
  path : String,
  text : String,
  check_timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  journal~ : RunJournal? = None,
) -> Bool {
  @fs.write_file(path_join(workspace, path), text) catch {
    _ => {
      restore_file_from_ref(workspace, reference, path)
      return false
    }
  }
  let result = run_moon_command(
    workspace,
    ["check", "--dry-run"],
    check_timeout_ms,
    timeout_command,
    target~,
    journal~,
    phase="schemata-import",
  )
  if result is CommandSuccess {
    return true
  }
  restore_file_from_ref(workspace, reference, path)
  false
}

///|
async fn prepare_schemata_pkg_runtime(
  workspace : String,
  reference : String,
  pkg_dir : String,
  check_timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  journal~ : RunJournal? = None,
) -> SchemataPkgRuntime? {
  guard plan_env_import(workspace, pkg_dir, target~) is Some(plan) else {
    return None
  }
  guard choose_schemata_runtime_file(workspace, pkg_dir) is Some(rt_rel_path) else {
    return None
  }
  let (env_alias, import_manifest) = match plan {
    ExistingEnvAlias(alias_) => (alias_, None)
    NewEnvImport(env_alias~, path~, text~) => {
      if !admit_schemata_manifest(
          workspace,
          reference,
          path,
          text,
          check_timeout_ms,
          timeout_command,
          target~,
          journal~,
        ) {
        stderr_line(
          "Schemata package \{pkg_dir}: runtime import preflight failed, using per-mutant execution",
        )
        return None
      }
      (env_alias, Some(path))
    }
  }
  let active_fn = "__mootant_schemata_active"
  let rt_src = schemata_runtime_source(
    env_alias, active_fn, "__mootant_schemata_cache", "__mootant_schemata_parse",
  )
  let rt_abs = path_join(workspace, rt_rel_path)
  @fs.write_file(rt_abs, rt_src) catch {
    _ => {
      if @fs.exists(rt_abs) {
        @fs.remove(rt_abs)
      }
      if import_manifest is Some(path) {
        restore_file_from_ref(workspace, reference, path)
      }
      return None
    }
  }
  Some({ rt_rel_path, active_fn, import_manifest, })
}

///|
async fn cleanup_unused_pkg_runtimes(
  schemata_ref : String,
  reference : String,
  file_states : Map[String, SchemataFileState],
  pkg_runtimes : Map[String, SchemataPkgRuntime],
) -> Unit {
  let pkg_used : Map[String, Bool] = Map([])
  for entry in file_states {
    if !entry.1.active_entries.is_empty() {
      pkg_used[entry.1.pkg_dir] = true
    }
  }
  let to_remove : Array[String] = []
  for entry in pkg_runtimes {
    if !pkg_used.contains(entry.0) {
      to_remove.push(entry.0)
    }
  }
  for pkg_dir in to_remove {
    match pkg_runtimes.get(pkg_dir) {
      Some(rt) => {
        let rt_abs = path_join(schemata_ref, rt.rt_rel_path)
        if @fs.exists(rt_abs) {
          @fs.remove(rt_abs)
        }
        if rt.import_manifest is Some(path) {
          restore_file_from_ref(schemata_ref, reference, path)
        }
        pkg_runtimes.remove(pkg_dir)
      }
      None => ()
    }
  }
}

///|
async fn apply_schemata_files(
  schemata_ref : String,
  reference : String,
  file_states : Map[String, SchemataFileState],
  pkg_runtimes : Map[String, SchemataPkgRuntime],
) -> Map[String, Map[Int32, Int32]] {
  let file_line_map : Map[String, Map[Int32, Int32]] = Map([])
  for entry in file_states {
    let state = entry.1
    if state.active_entries.is_empty() {
      restore_file_from_ref(schemata_ref, reference, state.path) catch {
        _ => ()
      }
      continue
    }
    let rt = match pkg_runtimes.get(state.pkg_dir) {
      Some(rt) => rt
      None => {
        state.active_entries = []
        restore_file_from_ref(schemata_ref, reference, state.path) catch {
          _ => ()
        }
        continue
      }
    }
    let result = rewrite_file_schemata(
      state.path,
      state.original_source,
      state.active_entries,
      rt.active_fn,
    )
    state.active_entries = state.active_entries.filter(item => {
      result.included_ids.contains(item.mutant_id) &&
      !result.fallback_ids.contains(item.mutant_id)
    })
    if state.active_entries.is_empty() {
      restore_file_from_ref(schemata_ref, reference, state.path) catch {
        _ => ()
      }
    } else {
      @fs.write_file(path_join(schemata_ref, state.path), result.rewritten)
      file_line_map[state.path] = result.line_to_id
    }
  }
  cleanup_unused_pkg_runtimes(
    schemata_ref, reference, file_states, pkg_runtimes,
  )
  file_line_map
}

///|
/// Build and type-check a schemata workspace for all un-reused active mutants.
/// Uses `moon check` diagnostics (and bounded bisection if needed) to evict
/// UNVIABLE or schemata-incompatible mutants to the fallback pool, then runs
/// an ID=0 sanity test pass that also warms up worker-0's `_build` directory.
async fn prepare_schemata(
  temp : String,
  reference : String,
  mutations : Array[Mutation],
  reuse : Array[MutationResult?],
  check_timeout_ms : Int32,
  test_timeout_ms : Int32,
  timeout_command : String?,
  target~ : String? = None,
  journal~ : RunJournal? = None,
) -> SchemataPlan {
  let schemata_ref = path_join(temp, "schemata-ref")
  let fallback : SchemataPlan = {
    ready: [],
    schemata_ref,
    warm_worker: None,
    direct_plan: None,
  }
  let all_unreused : Array[Int32] = []
  for i in 0..<mutations.length() {
    if reuse[i] is None {
      all_unreused.push(i)
    }
  }
  if all_unreused.is_empty() {
    return fallback
  }
  @fs.mkdir(schemata_ref, recursive=true)
  copy_tree(reference, reference, schemata_ref)
  let pkg_dirs = collect_pkg_dirs(schemata_ref)
  let file_states : Map[String, SchemataFileState] = Map([])
  for pos, idx in all_unreused {
    let mutation = mutations[idx]
    let path = mutation.path
    let pkg_dir = pkg_dir_of(pkg_dirs, path)
    let entry : SchemataEntry = {
      original_index: idx,
      mutant_id: pos + 1,
      mutation,
    }
    match file_states.get(path) {
      Some(state) => state.active_entries.push(entry)
      None => {
        let source = @fs.read_file(path_join(reference, path)).text() catch {
          _ => continue
        }
        file_states[path] = {
          path,
          pkg_dir,
          original_source: source,
          active_entries: [entry],
        }
      }
    }
  }
  // Admit packages independently so one rejected runtime import cannot
  // push already-admitted packages into the single-mutant pool.
  let pkg_runtimes : Map[String, SchemataPkgRuntime] = Map([])
  let needed_pkgs : Map[String, Bool] = Map([])
  for entry in file_states {
    needed_pkgs[entry.1.pkg_dir] = true
  }
  for pkg_dir, _ in needed_pkgs {
    if prepare_schemata_pkg_runtime(
        schemata_ref,
        reference,
        pkg_dir,
        check_timeout_ms,
        timeout_command,
        target~,
        journal~,
      )
      is Some(runtime) {
      pkg_runtimes[pkg_dir] = runtime
    }
  }
  let mut file_line_map = apply_schemata_files(
    schemata_ref, reference, file_states, pkg_runtimes,
  )
  // Phase 2: Fast `moon check` filtering loop.
  let max_rounds = 16
  let mut round = 0
  let mut check_ok = false
  while !file_line_map.is_empty() && round < max_rounds {
    round = round + 1
    match
      run_moon_command(
        schemata_ref,
        ["check"],
        check_timeout_ms,
        timeout_command,
        target~,
        journal~,
        phase="schemata-check",
      ) {
      CommandSuccess => {
        check_ok = true
        break
      }
      CommandTimeout => break
      CommandFailure => {
        let log = read_moon_output(schemata_ref).unwrap_or("")
        let (culprits, error_files) = parse_check_culprits(
          log, schemata_ref, file_line_map,
        )
        let evict_ids : Map[Int32, Bool] = Map([])
        for id in culprits {
          evict_ids[id] = true
        }
        if evict_ids.is_empty() {
          // Cascading/outer type error not anchored to a single arm line:
          // bisect or evict from the reported error file(s).
          let target_files = if error_files.is_empty() {
            let all : Array[String] = []
            for entry in file_line_map {
              all.push(entry.0)
            }
            all.sort()
            all
          } else {
            error_files
          }
          let mut evicted_any = false
          for file in target_files {
            match file_states.get(file) {
              Some(state) if !state.active_entries.is_empty() => {
                let n = state.active_entries.length()
                let cut = if n <= 1 { 0 } else { n / 2 }
                for i in cut..<n {
                  evict_ids[state.active_entries[i].mutant_id] = true
                }
                evicted_any = true
                break
              }
              _ => ()
            }
          }
          if !evicted_any {
            break
          }
        }
        for entry in file_states {
          let state = entry.1
          state.active_entries = state.active_entries.filter(item => {
            !evict_ids.contains(item.mutant_id)
          })
        }
        file_line_map = apply_schemata_files(
          schemata_ref, reference, file_states, pkg_runtimes,
        )
      }
    }
  }
  if !check_ok {
    return fallback
  }
  let ready : Array[SchemataEntry] = []
  for _, state in file_states {
    ready.append(state.active_entries)
  }
  if ready.is_empty() {
    return fallback
  }
  ready.sort_by((a, b) => a.original_index - b.original_index)
  // Sanity test ID=0 in worker-0 with `-v`: confirms zero behavior drift under
  // schemata, pre-builds worker-0's `_build` test binaries, and lets us capture
  // & verify a direct binary test plan.
  let warm_worker = path_join(temp, "schemata-worker-0")
  @fs.mkdir(warm_worker, recursive=true)
  copy_tree(schemata_ref, schemata_ref, warm_worker)
  let warm_manifest = snapshot_workspace(warm_worker)
  let sanity = run_moon_command(
    warm_worker,
    ["test", "-v", "--test-failure-json"],
    test_timeout_ms * 2,
    timeout_command,
    target~,
    journal~,
    phase="schemata-sanity",
  )
  let verbose_log = read_moon_output(warm_worker).unwrap_or("")
  let restored = try {
    sweep_workspace(warm_worker, schemata_ref, warm_manifest)
    true
  } catch {
    _ => false
  }
  if !restored || sanity != CommandSuccess {
    stderr_line(
      "warning: schemata ID=0 sanity test did not pass; falling back to per-mutant compilation",
    )
    force_rmdir(warm_worker) catch {
      _ => ()
    }
    return fallback
  }
  let direct_plan = build_and_verify_direct_plan(
    warm_worker,
    schemata_ref,
    warm_manifest,
    verbose_log,
    test_timeout_ms,
    timeout_command,
    journal~,
  )
  match direct_plan {
    Some(dp) =>
      progress(
        journal,
        "Direct runner: \{dp.commands.length()} test command(s) verified (\{dp.expected_total} tests)",
      )
    None => ()
  }
  { ready, schemata_ref, warm_worker: Some(warm_worker), direct_plan, }
}
