///|
fn annotation(row : Row, prefix : String) -> Json {
  let path = if prefix == "" { row.path } else { prefix + "/" + row.path }
  let message = if row.outcome == "SURVIVED" {
    "The test oracle did not kill this mutant."
  } else {
    "This mutant exceeded a check or test timeout."
  }
  Json::object({
    "annotation_level": "warning",
    "end_line": Json(row.line),
    "evidence": Json::object({
      "group": Json(row.group),
      "original": Json(row.original),
      "outcome": Json(row.outcome),
      "replacement": Json(row.replacement),
    }),
    "message": Json(message),
    "mutant_id": Json(row.id),
    "path": Json(path),
    "rerun": Json::object({
      "mutant_id": Json(row.id),
      "strategy": "repeat-original-invocation-and-locate-id",
    }),
    "start_line": Json(row.line),
    "title": Json("Mootant " + row.outcome),
  })
}

///|
fn report_digest(raw : Bytes) -> String {
  @crypto.bytes_to_hex_string(@crypto.sha256(raw))
}

///|
/// The wire format orders object keys independently of the input manifest.
fn ordered_selection(fields : Map[String, Json]) -> Json {
  let keys = fields.keys().collect()
  keys.sort_by(String::lexical_compare)
  let ordered = Map([])
  for key in keys {
    ordered[key] = match fields[key] {
      Object(nested) => ordered_selection(nested)
      value => value
    }
  }
  Json::object(ordered)
}

///|
/// Compare the exact transport bytes with the caller's attestation before
/// decoding, then validate every row before applying the display cap.
fn annotations(raw : Bytes, expected : Manifest, cap : Int32) -> Json raise {
  guard cap >= 0 else { raise Invalid("invalid annotation cap") }
  guard report_digest(raw) == expected.digest else {
    raise Invalid("report SHA-256 does not match the current invocation")
  }
  let rows = verify_report(decode(raw), expected)
  rows.sort_by((a, b) => {
    if a.path != b.path {
      @utf8.encode(a.path).lexical_compare(@utf8.encode(b.path))
    } else if a.line != b.line {
      a.line.compare(b.line)
    } else {
      a.id.compare(b.id)
    }
  })
  let emitted = rows
    .iter()
    .take(cap)
    .map(row => annotation(row, expected.prefix))
    .collect()
  Json::object({
    "annotations": Json(emitted),
    "report_sha256": Json(expected.digest),
    "run_id": Json(expected.run_id),
    "selection": ordered_selection(expected.selection),
    "summary": Json::object({
      "annotation_cap": Json(cap),
      "eligible": Json(rows.length()),
      "emitted": Json(emitted.length()),
      "omitted": Json(rows.length() - emitted.length()),
      "truncated": Json(emitted.length() < rows.length()),
    }),
    "target": expected.target,
    "test_scope": expected.scope,
    "version": 1,
  })
}

///|
let usage = "usage: pr_annotations --report FILE --manifest FILE --annotation-cap N"

///|
fn parse_options(args : Array[String]) -> (String, String, Int32) raise {
  let flags = Map([])
  let mut i = 1
  while i < args.length() {
    let name = args[i]
    guard name is ("--report" | "--manifest" | "--annotation-cap") &&
      !flags.contains(name) &&
      args.get(i + 1) is Some(value) &&
      !value.is_empty() &&
      !value.has_prefix("--") else {
      raise Invalid(usage)
    }
    flags[name] = value
    i += 2
  }
  guard flags.get("--report") is Some(report) &&
    flags.get("--manifest") is Some(path) &&
    flags.get("--annotation-cap") is Some(limit) else {
    raise Invalid(usage)
  }
  guard limit.iter().all(c => c.is_ascii_digit()) else {
    raise Invalid("invalid annotation cap")
  }
  let cap = @string.parse_int(limit, radix=10) catch {
    _ => raise Invalid("invalid annotation cap")
  }
  (report, path, cap)
}

///|
async fn run(args : Array[String]) -> String {
  if args is [_, "--help" | "-h"] {
    return usage
  }
  let (report, path, cap) = parse_options(args)
  let expected = manifest(decode(@fs.read_file(path).binary()))
  annotations(@fs.read_file(report).binary(), expected, cap).stringify(indent=2)
}

///|
async fn main {
  let output = run(@env.args()) catch {
    error => {
      let message = match error {
        Invalid(msg) => msg
        _ => "unable to read or decode input"
      }
      @stdio.stderr.write("pr_annotations: " + message + "\n")
      @env.exit(2)
    }
  }
  @stdio.stdout.write(output + "\n")
}
