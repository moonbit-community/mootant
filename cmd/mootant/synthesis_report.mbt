///|
#derive(ToJson)
priv struct TestPatchInfo {
  path : String
  test_file : String
  test_name : String
  call : String
  expected : String
  assertion : String
  mutant_ids : Array[String]
}

///|
#derive(ToJson)
priv struct TestSynthesis {
  oracle : String
  review_required : Bool
  patches : Array[TestPatchInfo]
  skipped : Map[String, String]
}

///|
/// Publish only after input fingerprint validation. Existing hand-edited
/// files are protected by the same ownership index as survivor diffs.
async fn publish_test_patches(
  dir : String,
  results : Array[MutationResult],
  drafts : TestDrafts,
) -> TestSynthesis {
  let files = sync_outputs(dir, "patches", ".patch", results, r => {
    drafts.patches.get(mutation_id(r.mutation)).map(v => v.patch.diff)
  })
  let written = Map(files.map(file => (file, true)))
  let patches = []
  let skipped = drafts.skipped.copy()
  for leader, verified in drafts.patches {
    let path = "patches/" + leader + ".patch"
    if written.contains(path) {
      patches.push(TestPatchInfo::{
        path,
        test_file: verified.patch.path,
        test_name: verified.patch.name,
        call: verified.call,
        expected: verified.expected,
        assertion: verified.patch.assertion,
        mutant_ids: verified.mutant_ids,
      })
    } else {
      for id in verified.mutant_ids {
        skipped[id] = "output-protected"
      }
    }
  }
  { oracle: "observed", review_required: true, patches, skipped, }
}

///|
fn TestSynthesis::describe(
  self : TestSynthesis,
  report_path : String,
) -> String {
  let dir = @path.Path(report_path).dirname().to_string()
  let out = StringBuilder()
  out.write_string(
    "Test synthesis: \{self.patches.length()} patch(es), \{self.skipped.length()} skipped\n",
  )
  if !self.patches.is_empty() {
    out.write_string(
      "Review observed expectations before applying. No tests were changed.\n",
    )
  }
  for patch in self.patches {
    let ids = patch.mutant_ids.join(", ")
    if !patch.assertion.contains(patch.call) {
      out.write_string("  Observe: \{patch.call}\n")
    }
    out.write_string("  \{patch.assertion} [\{ids}]\n")
    out.write_string("  Patch: \{path_join(dir, patch.path)}\n")
  }
  for id, reason in self.skipped {
    out.write_string("  Skipped \{id}: \{reason}\n")
  }
  out.to_string()
}
