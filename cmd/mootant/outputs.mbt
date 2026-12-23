///|
/// Each output folder tracks the last bytes written by mootant. A name or
/// comment alone cannot distinguish a generated file from a user's work.
let output_index = ".mootant-generated.json"

///|
async fn output_kind(path : String) -> @fs.FileKind {
  @fs.kind(path, follow_symlink=false) catch {
    @os_error.OSError(_) as err if err.is_ENOENT() => Unknown
    err => raise err
  }
}

///|
/// Only mutant basenames are accepted. Never use paths supplied by the index.
fn generated_name(name : String, suffix : String) -> Bool {
  name.length() == 18 + suffix.length() &&
  name.has_prefix("m-") &&
  name.has_suffix(suffix) &&
  name[2:18].iter().all(ch => ch.is_ascii_hexdigit())
}

///|
async fn recorded_outputs(dir : String, suffix : String) -> Map[String, String] {
  let path = path_join(dir, output_index)
  match output_kind(path) {
    Unknown => return Map([])
    Regular => ()
    _ => fail("invalid output index \{path}")
  }
  let json = @json.parse(@fs.read_file(path).text())
  guard json is Object(top) &&
    top.get("mootant_generated_v1") is Some(Object(entries)) else {
    fail("unrecognized output index \{path}")
  }
  let previous = Map([])
  for name, hash in entries {
    guard generated_name(name, suffix) && hash is String(digest) else {
      fail("invalid output entry in \{path}")
    }
    previous[name] = digest
  }
  previous
}

///|
async fn unchanged_output(path : String, expected : String?) -> Bool {
  guard expected is Some(hash) && output_kind(path) is Regular else {
    return false
  }
  fingerprint_hex(fnv1a(@fs.read_file(path).binary())) == hash
}

///|
/// Replace by rename so a hard link cannot redirect a write. Never truncate
/// an unrelated file if the staging name is already taken.
async fn replace_output(path : String, text : String) -> Unit {
  let next = path + ".mootant-next"
  @fs.write_file(next, text, create_mode=CreateNew, permission=0o600)
  errdefer @fs.remove(next, allow_missing=true)
  @fs.rename(next, path, replace=true)
}

///|
/// Stream one artifact at a time and report only successful writes. A
/// modified or untracked destination stays untouched, even for a live ID.
async fn sync_outputs(
  output_dir : String,
  folder : String,
  suffix : String,
  results : Array[MutationResult],
  render : async (MutationResult) -> String?,
) -> Array[String] {
  let dir = path_join(output_dir, folder)
  @fs.mkdir(dir, recursive=true, allow_exist=true)
  guard output_kind(dir) is Directory else {
    fail("expected output directory: \{dir}")
  }
  let previous = recorded_outputs(dir, suffix)
  let written : Map[String, String] = Map([])
  let listed = []
  for result in results {
    guard render(result) is Some(text) else { continue }
    let name = mutation_id(result.mutation) + suffix
    let path = path_join(dir, name)
    if output_kind(path) is Unknown {
      @fs.write_file(path, text, create_mode=CreateNew)
    } else if unchanged_output(path, previous.get(name)) {
      replace_output(path, text)
    } else {
      stderr_line("warning: keeping untracked or edited file \{path}")
      continue
    }
    written[name] = fingerprint_text(text)
    listed.push("\{folder}/\{name}")
  }
  for name, hash in previous {
    let path = path_join(dir, name)
    if !written.contains(name) && unchanged_output(path, Some(hash)) {
      @fs.remove(path)
    }
  }
  let index = Json({ "mootant_generated_v1": written })
  replace_output(path_join(dir, output_index), index.stringify(indent=2) + "\n")
  listed
}

///|
/// Custom output directories can sit anywhere in the module. Scope exclusion
/// to unchanged generated sources, never a whole user-selected subtree.
async fn generated_sources(dir : String) -> Map[String, String] {
  let folder = @path.Path(dir).basename()
  if folder == "properties" || folder == "regressions" {
    recorded_outputs(dir, ".mbt") catch {
      _ => Map([])
    }
  } else {
    Map([])
  }
}

///|
async fn module_entries(dir : String) -> Array[String] {
  let names = @fs.readdir(dir, include_hidden=true, sort=true)
  guard names.contains(output_index) else { return names }
  let generated = generated_sources(dir)
  let entries = []
  for name in names {
    if !unchanged_output(path_join(dir, name), generated.get(name)) {
      entries.push(name)
    }
  }
  entries
}
