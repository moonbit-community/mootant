///|
/// Keep in sync with `version` in the module's moon.mod; a test guards it.
let mootant_version : String = "0.6.0"

///|
fn print_help() -> Unit {
  println(
    (
      #|mootant - mutation testing for MoonBit
      #|Community fork of turtles.mbt, maintained separately at moonbit-community/mootant.
      #|
      #|Usage: mootant [OPTIONS]
      #|
      #|Options:
      #|  -d, --dir <PATH>        MoonBit module directory (default: .)
      #|      --target <TARGET>   Moon backend for check/test/planning (e.g. native, all)
      #|      --timeout <SECS>    Per-command timeout (default: 60)
      #|  -j, --jobs <N>          Run up to N mutants in parallel (default: 1)
      #|      --fail-under <PCT>  Exit 1 if the mutation score is below PCT (0-100)
      #|      --file <TEXT>       Match path substrings (repeat for alternatives)
      #|      --in-diff <FILE>    Select mutants intersecting validated added lines
      #|      --only <ID>         Recheck exact IDs (repeat or comma-separate)
      #|      --rerun-survivors   Recheck prior SURVIVED and TIMEOUT IDs
      #|      --from-report <FILE>  Choose the completed report for --rerun-survivors
      #|      --agent             Compact findings, witnesses and recheck commands
      #|      --format <FORMAT>   stdout: text (default), json, or jsonl
      #|      --json <PATH>       Export report or list as JSON (- for stdout)
      #|      --retain-logs       Keep bounded command logs, which may contain secrets
      #|      --output-dir <DIR>  Report + survivor diffs (default: <dir>/.mootant)
      #|      --iterate           Reuse KILLED/UNVIABLE from the previous report
      #|      --timeout-multiplier <N>  Timeout = N x baseline (floor 10s)
      #|      --affected          Experimental: scope tests to affected packages
      #|      --operators <LIST>  Comma-separated operator groups (overrides
      #|                        mootant.toml; opt-in: body, boundary, projection,
      #|                        algebraic, adt, unshare, callback, overshoot,
      #|                        schedule, force, representative, bitwise, shift,
      #|                        modulo, negation)
      #|      --emit-regressions  Write regression-test templates for property kills
      #|      --emit-properties   Write property-test suggestions for survivors
      #|      --synthesize-tests  Verify test-only patches for survivors (review observed values)
      #|      --pbt-witness       Differential QuickCheck witness for survivors
      #|      --pbt-amplify <N>   Re-run survivor properties with N x count and fresh seeds
      #|      --no-schemata       Disable mutant schemata (compile each mutant separately)
      #|      --list              List mutations without running tests
      #|      --version           Print the mootant version and exit
      #|  -h, --help              Print help
      #|
      #|Default groups: comparison, boolean, arithmetic, literal, condition
      #|  mootant --list --format json
      #|  mootant --agent --file src/math.mbt --pbt-witness
      #|  mootant --agent --synthesize-tests --operators boundary
      #|  mootant --agent --rerun-survivors
      #|Exit 0: listed or gate passed. Exit 1: survivor, timeout or gate missed.
      #|Agent runs also exit 1 for no viable mutants or skipped files.
      #|Exit 2: invalid arguments, unverified ID, setup, baseline or output error.
      #|Read last-run.json before using report.json. Empty scores prove nothing.
    ),
  )
}

///|
fn option_value(args : Array[String], index : Int32) -> String raise {
  guard index + 1 < args.length() &&
    args[index + 1] != "" &&
    (!args[index + 1].has_prefix("-") || args[index + 1] == "-") else {
    fail("\{args[index]} requires a value (use ./ for paths starting with '-')")
  }
  args[index + 1]
}

///|
fn parse_args(args : Array[String]) -> Config raise {
  let mut dir = "."
  let mut target : String? = None
  let mut timeout_ms = 60000
  let mut jobs = 1
  let mut fail_under : Double? = None
  let mut list = false
  let file_filters = []
  let only : Array[String] = []
  let mut rerun_survivors = false
  let mut from_report = None
  let mut retain_logs = false
  let mut agent = false
  let mut format : OutputFormat? = None
  let mut in_diff : String? = None
  let mut json_report : String? = None
  let mut timeout_multiplier : Double? = None
  let mut iterate = false
  let mut output_dir : String? = None
  let mut affected = false
  let cli_operators : Array[OperatorGroup] = []
  let mut emit_regressions = false
  let mut emit_properties = false
  let mut synthesize_tests = false
  let mut pbt_witness = false
  let mut pbt_amplify : Int32? = None
  let mut schemata = true
  let mut i = 1
  // Every iteration must consume at least one argument, so the loop can run
  // at most args.length() times; more steps means the cursor went backwards.
  let mut steps = 0
  while i < args.length() {
    steps = steps + 1
    guard steps <= args.length() else {
      fail("internal error: argument parser made no progress")
    }
    let arg = args[i]
    match arg {
      "-h" | "--help" => {
        print_help()
        @env.exit(0)
      }
      "--version" => {
        println("mootant \{mootant_version}")
        @env.exit(0)
      }
      "--agent" => agent = true
      "--retain-logs" => retain_logs = true
      "--rerun-survivors" => rerun_survivors = true
      "--from-report" => {
        guard from_report is None else {
          fail("--from-report may only be given once")
        }
        from_report = Some(option_value(args, i))
        i += 1
      }
      "--only" => {
        for raw in option_value(args, i).split(",") {
          let id = raw.trim().to_owned()
          guard generated_name(id, "") else {
            fail("--only expects m- followed by 16 hex digits: \{id}")
          }
          if !only.contains(id) {
            only.push(id)
          }
        }
        i += 1
      }
      "--format" => {
        guard format is None else { fail("--format may only be given once") }
        format = Some(
          match option_value(args, i) {
            "text" => Text
            "json" => JsonOutput
            "jsonl" => JsonLines
            _ => fail("--format expects text, json or jsonl")
          },
        )
        i += 1
      }
      "-d" | "--dir" => {
        dir = option_value(args, i)
        i += 1
      }
      "--target" => {
        guard target is None else { fail("--target may only be given once") }
        target = Some(option_value(args, i))
        i += 1
      }
      "--timeout" => {
        guard i + 1 < args.length() else { fail("--timeout requires seconds") }
        i = i + 1
        let seconds = @string.parse_int(args[i]) catch {
          _ => fail("invalid timeout: \{args[i]}")
        }
        guard seconds > 0 else { fail("--timeout must be greater than zero") }
        timeout_ms = seconds * 1000
      }
      "--file" => {
        file_filters.push(option_value(args, i))
        i += 1
      }
      "--in-diff" => {
        guard in_diff is None else { fail("--in-diff may only be given once") }
        guard i + 1 < args.length() else { fail("--in-diff requires a path") }
        i = i + 1
        guard args[i] != "" && args[i] != "-" && !args[i].has_prefix("--") else {
          fail(
            "--in-diff requires a non-empty file path (standard input is not supported)",
          )
        }
        in_diff = Some(args[i])
      }
      "--json" => {
        guard json_report is None else { fail("--json may only be given once") }
        json_report = Some(option_value(args, i))
        i += 1
      }
      "-j" | "--jobs" => {
        guard i + 1 < args.length() else { fail("--jobs requires a count") }
        i = i + 1
        let count = @string.parse_int(args[i]) catch {
          _ => fail("invalid jobs: \{args[i]}")
        }
        guard count > 0 else { fail("--jobs must be a positive integer") }
        jobs = count
      }
      "--fail-under" => {
        guard i + 1 < args.length() else {
          fail("--fail-under requires a percentage")
        }
        i = i + 1
        let threshold = @string.parse_double(args[i]) catch {
          _ => fail("invalid fail-under threshold: \{args[i]}")
        }
        guard threshold >= 0.0 && threshold <= 100.0 else {
          fail("--fail-under must be between 0 and 100")
        }
        fail_under = Some(threshold)
      }
      "--iterate" => iterate = true
      "--affected" => affected = true
      "--operators" => {
        guard i + 1 < args.length() else {
          fail("--operators requires a group list")
        }
        i = i + 1
        for part in args[i].split(",") {
          let name = part.trim().to_owned()
          guard name != "" else { fail("invalid --operators list: \{args[i]}") }
          cli_operators.push(operator_group_from_string(name))
        }
      }
      "--emit-regressions" => emit_regressions = true
      "--emit-properties" => emit_properties = true
      "--synthesize-tests" => synthesize_tests = true
      "--pbt-witness" => pbt_witness = true
      "--pbt-amplify" => {
        guard i + 1 < args.length() else {
          fail("--pbt-amplify requires a factor")
        }
        i = i + 1
        let factor = @string.parse_int(args[i]) catch {
          _ => fail("invalid pbt-amplify factor: \{args[i]}")
        }
        guard factor >= 1 else { fail("--pbt-amplify must be >= 1") }
        pbt_amplify = Some(factor)
      }
      "--output-dir" => {
        guard output_dir is None else {
          fail("--output-dir may only be given once")
        }
        output_dir = Some(option_value(args, i))
        i += 1
      }
      "--timeout-multiplier" => {
        guard i + 1 < args.length() else {
          fail("--timeout-multiplier requires a factor")
        }
        i = i + 1
        let factor = @string.parse_double(args[i]) catch {
          _ => fail("invalid timeout multiplier: \{args[i]}")
        }
        guard factor > 0.0 else {
          fail("--timeout-multiplier must be greater than zero")
        }
        timeout_multiplier = Some(factor)
      }
      "--schemata" => schemata = true
      "--no-schemata" => schemata = false
      "--list" => list = true
      other => fail("unknown argument: \{other} (try --help)")
    }
    i = i + 1
  }
  guard !rerun_survivors || only.is_empty() else {
    fail("--only and --rerun-survivors are mutually exclusive")
  }
  guard from_report is None || rerun_survivors else {
    fail("--from-report requires --rerun-survivors")
  }
  guard !synthesize_tests || !list else {
    fail(
      "--synthesize-tests needs test execution and cannot be used with --list",
    )
  }
  if rerun_survivors || !only.is_empty() {
    guard in_diff is None else {
      fail("recheck IDs directly without --in-diff")
    }
  }
  if json_report == Some("-") {
    guard format is None || format == Some(JsonOutput) else {
      fail("--json - requires --format json")
    }
    format = Some(JsonOutput)
    json_report = None
  }
  {
    executable: args.get(0).unwrap_or("mootant"),
    format: format.unwrap_or(Text),
    agent,
    only,
    rerun_survivors,
    from_report,
    retain_logs,
    dir,
    target,
    timeout_ms,
    jobs,
    fail_under,
    list,
    file_filters,
    in_diff,
    json_report,
    timeout_multiplier,
    iterate,
    output_dir,
    affected,
    operators: if cli_operators.is_empty() {
      None
    } else {
      Some(cli_operators)
    },
    emit_regressions,
    emit_properties,
    synthesize_tests,
    pbt_witness,
    pbt_amplify,
    schemata,
  }
}

///|
fn config_is_space(byte : Byte) -> Bool {
  byte == b' ' || byte == b'\t' || byte == b'\n' || byte == b'\r'
}

///|
fn config_skip_space_and_comments(bytes : Bytes, position : Ref[Int32]) -> Unit {
  while true {
    while position.val < bytes.length() && config_is_space(bytes[position.val]) {
      position.val = position.val + 1
    }
    if position.val >= bytes.length() || bytes[position.val] != b'#' {
      break
    }
    while position.val < bytes.length() && bytes[position.val] != b'\n' {
      position.val = position.val + 1
    }
  }
}

///|
fn config_error(bytes : Bytes, position : Int32, message : String) -> String {
  let mut line = 1
  let mut column = 1
  let mut i = 0
  while i < position && i < bytes.length() {
    if bytes[i] == b'\n' {
      line = line + 1
      column = 1
    } else {
      column = column + 1
    }
    i = i + 1
  }
  "\{message} at \{line}:\{column}"
}

///|
fn config_consume(
  bytes : Bytes,
  position : Ref[Int32],
  expected : Byte,
) -> Bool {
  if position.val < bytes.length() && bytes[position.val] == expected {
    position.val = position.val + 1
    true
  } else {
    false
  }
}

///|
fn config_expect(
  bytes : Bytes,
  position : Ref[Int32],
  expected : Byte,
) -> Unit raise {
  guard config_consume(bytes, position, expected) else {
    fail(
      config_error(bytes, position.val, "expected configuration punctuation"),
    )
  }
}

///|
fn config_parse_key(bytes : Bytes, position : Ref[Int32]) -> String raise {
  let start = position.val
  while position.val < bytes.length() {
    let byte = bytes[position.val]
    let valid = (byte >= b'a' && byte <= b'z') ||
      (byte >= b'A' && byte <= b'Z') ||
      (byte >= b'0' && byte <= b'9') ||
      byte == b'_' ||
      byte == b'-'
    if !valid {
      break
    }
    position.val = position.val + 1
  }
  guard start != position.val else {
    fail(config_error(bytes, position.val, "expected a configuration key"))
  }
  @utf8.decode(bytes[start:position.val])
}

///|
fn config_parse_string(bytes : Bytes, position : Ref[Int32]) -> String raise {
  config_expect(bytes, position, b'"')
  let output = @buffer.Buffer()
  // Each iteration consumes at least one byte, so a step count beyond the
  // input size means the cursor went backwards instead of advancing.
  let mut steps = 0
  while position.val < bytes.length() {
    steps = steps + 1
    guard steps <= bytes.length() else {
      fail(config_error(bytes, position.val, "unterminated string"))
    }
    let byte = bytes[position.val]
    position.val = position.val + 1
    match byte {
      b'"' => return @utf8.decode(output.to_bytes())
      b'\\' => {
        guard position.val < bytes.length() else {
          fail(config_error(bytes, position.val, "unterminated string escape"))
        }
        let escaped = bytes[position.val]
        position.val = position.val + 1
        match escaped {
          b'"' => output.write_byte(b'"')
          b'\\' => output.write_byte(b'\\')
          b'n' => output.write_byte(b'\n')
          b'r' => output.write_byte(b'\r')
          b't' => output.write_byte(b'\t')
          _ =>
            fail(
              config_error(
                bytes,
                position.val,
                "unsupported string escape; use \", \\\\, \\n, \\r, or \\t",
              ),
            )
        }
      }
      b'\n' | b'\r' =>
        fail(config_error(bytes, position.val, "newline in quoted string"))
      _ => output.write_byte(byte)
    }
  }
  fail(config_error(bytes, position.val, "unterminated quoted string"))
}

///|
fn config_parse_string_array(
  bytes : Bytes,
  position : Ref[Int32],
) -> Array[String] raise {
  config_expect(bytes, position, b'[')
  let values : Array[String] = []
  while true {
    config_skip_space_and_comments(bytes, position)
    if config_consume(bytes, position, b']') {
      return values
    }
    values.push(config_parse_string(bytes, position))
    config_skip_space_and_comments(bytes, position)
    if config_consume(bytes, position, b',') {
      continue
    }
    if config_consume(bytes, position, b']') {
      return values
    }
    fail(
      config_error(bytes, position.val, "expected ',' or ']' after array item"),
    )
  } nobreak {
    values
  }
}

///|
fn parse_project_config(source : String) -> ProjectConfig raise {
  let bytes = @utf8.encode(source)
  let position = Ref(0)
  let include_patterns : Array[String] = []
  let exclude_patterns : Array[String] = []
  let operators : Array[OperatorGroup] = []
  let mut operators_set = false
  let mut include_set = false
  let mut exclude_set = false
  while true {
    config_skip_space_and_comments(bytes, position)
    if position.val >= bytes.length() {
      break
    }
    let key = config_parse_key(bytes, position)
    config_skip_space_and_comments(bytes, position)
    config_expect(bytes, position, b'=')
    config_skip_space_and_comments(bytes, position)
    let values = config_parse_string_array(bytes, position)
    match key {
      "include" => {
        guard !include_set else {
          fail(config_error(bytes, position.val, "duplicate include key"))
        }
        include_set = true
        for value in values {
          include_patterns.push(value)
        }
      }
      "exclude" => {
        guard !exclude_set else {
          fail(config_error(bytes, position.val, "duplicate exclude key"))
        }
        exclude_set = true
        for value in values {
          exclude_patterns.push(value)
        }
      }
      "operators" => {
        guard !operators_set else {
          fail(config_error(bytes, position.val, "duplicate operators key"))
        }
        operators_set = true
        for value in values {
          operators.push(operator_group_from_string(value))
        }
      }
      other =>
        fail(
          config_error(
            bytes,
            position.val,
            "unknown key \{other}; expected include, exclude, or operators",
          ),
        )
    }
  }
  {
    include_patterns,
    exclude_patterns,
    operators: if operators_set {
      Some(operators)
    } else {
      None
    },
  }
}

///|
async fn load_project_config(root : String) -> ProjectConfig {
  let path = @path.Path(root).join(Path("mootant.toml")).to_string()
  if !@fs.exists(path) {
    return default_project_config()
  }
  let source = @fs.read_file(path).text()
  parse_project_config(source) catch {
    error => fail("invalid \{path}: \{error}")
  }
}
