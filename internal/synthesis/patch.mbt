///|
/// Both replay and publication use the same bytes. The only permitted
/// change is adding a new white-box test file in the function's package.
pub struct Patch {
  filename : String
  path : String
  name : String
  source : String
  assertion : String
  diff : String
}

///|
pub fn safe_package(pkg : String) -> Bool {
  if pkg != "." {
    for part in pkg.split("/") {
      guard !part.is_empty() &&
        !part.has_prefix(".") &&
        part
        .iter()
        .all(c => {
          c.is_ascii_alphabetic() ||
          c.is_ascii_digit() ||
          c == '_' ||
          c == '-' ||
          c == '.'
        }) else {
        return false
      }
    }
  }
  true
}

///|
pub fn Candidate::patch(
  self : Candidate,
  pkg : String,
  token : String,
) -> Patch? {
  guard identifier(token) && safe_package(pkg) else { return None }
  let filename = "mootant_\{token}_wbtest.mbt"
  let path = if pkg == "." { filename } else { pkg + "/" + filename }
  let function = self.call.before("(").unwrap()
  let name = "mootant \{function} regression \{token}"
  let lines = [
    "///|",
    "test \"\{name}\" {",
    "  // Observed behavior. Confirm this expectation against the specification.",
  ]
  for line in self.sample.setup {
    lines.push("  " + line)
  }
  let assertion = if self.sample.shape is Tags(_) {
    "assert_true(\{self.sample.observe} is \{self.expected})"
  } else {
    "assert_eq(\{self.sample.observe}, \{self.expected})"
  }
  lines.push("  " + assertion)
  lines.push("}")
  let diff = [
    "diff --git a/\{path} b/\{path}",
    "new file mode 100644",
    "--- /dev/null",
    "+++ b/\{path}",
    "@@ -0,0 +1,\{lines.length()} @@",
  ]
  for line in lines {
    diff.push("+" + line)
  }
  Some({
    filename,
    assertion,
    path,
    name,
    source: lines.join("\n") + "\n",
    diff: diff.join("\n") + "\n",
  })
}
