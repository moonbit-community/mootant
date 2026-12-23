///|
/// Diagnostics use fixed labels. No untrusted input is interpolated into a
/// log line, even when a report contains a workflow command.
priv suberror Invalid {
  Invalid(String)
}

///|
fn decode(raw : Bytes) -> Map[String, Json] raise {
  let value = @json.parse(
    @utf8.decode(raw),
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  guard value is Object(fields) else { raise Invalid("expected a JSON object") }
  fields
}

///|
fn required(fields : Map[String, Json], key : String) -> Json raise {
  guard fields.get(key) is Some(value) else { raise Invalid("missing " + key) }
  value
}

///|
fn object_field(
  fields : Map[String, Json],
  key : String,
) -> Map[String, Json] raise {
  guard required(fields, key) is Object(value) else {
    raise Invalid("invalid " + key)
  }
  value
}

///|
fn array_field(fields : Map[String, Json], key : String) -> Array[Json] raise {
  guard required(fields, key) is Array(value) else {
    raise Invalid("invalid " + key)
  }
  value
}

///|
/// Preserve numeric tokens to reject booleans, fractions and exponents
/// even when they happen to compare equal to an integer.
fn integer(value : Json, key : String, min~ : Int32 = 0) -> Int32 raise {
  guard value is Number(n, repr~) &&
    n >= min.to_double() &&
    n <= 2147483647.0 &&
    n.to_int().to_double() == n else {
    raise Invalid("invalid " + key)
  }
  if repr is Some(spelling) &&
    spelling != "-0" &&
    !spelling.iter().all(c => c.is_ascii_digit()) {
    raise Invalid("invalid " + key)
  }
  n.to_int()
}

///|
fn count(fields : Map[String, Json], key : String) -> Int32 raise {
  integer(required(fields, key), key)
}

///|
fn text(value : Json, key : String) -> String raise {
  guard value is String(s) &&
    !s.is_empty() &&
    s.iter().all(c => c.is_printable()) else {
    raise Invalid("invalid " + key)
  }
  s
}

///|
fn hex_string(value : Json, length : Int32, label : String) -> String raise {
  guard value is String(s) &&
    s.length() == length &&
    s.iter().all(c => c is ('0'..<='9' | 'a'..<='f')) else {
    raise Invalid("invalid " + label)
  }
  s
}

///|
fn mutant_id(value : Json) -> String raise {
  guard value is String(s) && s.has_prefix("m-") else {
    raise Invalid("invalid mutant ID")
  }
  ignore(hex_string(Json(s[2:].to_owned()), 16, "mutant ID"))
  s
}

///|
fn duration(value : Json) -> Unit raise {
  guard value is String(s) &&
    !s.is_empty() &&
    s.length() <= 19 &&
    (s == "0" || !s.has_prefix("0")) &&
    s.iter().all(c => c.is_ascii_digit()) &&
    (s.length() < 19 || s <= "9223372036854775807") else {
    raise Invalid("invalid duration")
  }
}

///|
fn source_path(value : Json) -> String raise {
  let path = text(value, "source path")
  if path.contains("\\") ||
    (
      path.length() >= 2 &&
      path[0] is ('A'..<='Z' | 'a'..<='z') &&
      path[1] == ':'
    ) {
    raise Invalid("unsafe source path")
  }
  for part in path.split("/") {
    if part.to_lower() is ("" | "." | ".." | ".git") {
      raise Invalid("unsafe source path")
    }
  }
  path
}

///|
fn fingerprints(fields : Map[String, Json]) -> Map[String, Json] raise {
  let files = object_field(fields, "files")
  guard !files.is_empty() else { raise Invalid("missing source fingerprints") }
  for path, digest in files {
    ignore(source_path(Json(path)))
    ignore(hex_string(digest, 16, "file fingerprint"))
  }
  files
}

///|
fn diff_selection(fields : Map[String, Json]) -> Map[String, Json] raise {
  let s = object_field(fields, "selection")
  guard s.length() == 10 &&
    count(s, "version") == 1 &&
    required(s, "scope") == "diff" else {
    raise Invalid("expected selection version 1 with diff scope")
  }
  guard required(s, "shard") is Null && count(s, "shard_excluded") == 0 else {
    raise Invalid("unsupported shard selection")
  }
  let diff = object_field(s, "diff")
  guard diff.length() == 3 &&
    required(diff, "fingerprint_algorithm") == "fnv1a64-v1" &&
    required(diff, "validation") == "represented-new-side-v1" else {
    raise Invalid("unknown diff contract")
  }
  ignore(hex_string(required(diff, "fingerprint"), 16, "diff fingerprint"))
  let selected = count(s, "selected")
  guard count(s, "classified") == selected &&
    count(s, "discovered").to_int64() ==
    count(s, "diff_excluded").to_int64() +
    count(s, "target_inactive").to_int64() +
    selected.to_int64() else {
    raise Invalid("inconsistent selection counts")
  }
  s
}

///|
priv struct Manifest {
  run_id : String
  module_path : String
  prefix : String
  target : Json
  scope : Json
  digest : String
  selection : Map[String, Json]
  files : Map[String, Json]
  lines : Map[String, Int32]
}

///|
fn manifest(fields : Map[String, Json]) -> Manifest raise {
  guard count(fields, "version") == 1 else {
    raise Invalid("unknown manifest version")
  }
  guard count(fields, "exit_code") is (0 | 1) else {
    raise Invalid("current invocation did not complete")
  }
  let target = required(fields, "target")
  if !(target is Null) {
    ignore(text(target, "expected target"))
  }
  let scope = required(fields, "test_scope")
  guard scope is (String("module") | String("affected")) else {
    raise Invalid("unknown test scope")
  }
  let selection = diff_selection(fields)
  let lines = Map([])
  for id, line in object_field(fields, "selected_lines") {
    ignore(mutant_id(Json(id)))
    lines[id] = integer(line, "expected mutant line", min=1)
  }
  guard lines.length() == count(selection, "selected") else {
    raise Invalid("inconsistent selected IDs")
  }
  guard required(fields, "module_prefix") is String(prefix) else {
    raise Invalid("invalid module prefix")
  }
  if prefix != "" {
    ignore(source_path(Json(prefix)))
  }
  {
    run_id: text(required(fields, "run_id"), "run_id"),
    module_path: text(required(fields, "module"), "module"),
    prefix,
    target,
    scope,
    selection,
    files: fingerprints(fields),
    lines,
    digest: hex_string(required(fields, "report_sha256"), 64, "report SHA-256"),
  }
}
