///|
using @mutation {
  type OperatorGroup,
  type Mutation,
  type SkippedBlock,
  operator_group_from_string,
  operator_group_name,
  operator_group_default_enabled,
  visibility_name,
  apply_mutation,
}

///|
struct ProjectConfig {
  include_patterns : Array[String]
  exclude_patterns : Array[String]
  operators : Array[OperatorGroup]?
}

///|
fn default_project_config() -> ProjectConfig {
  { include_patterns: [], exclude_patterns: [], operators: None, }
}

///|
fn ProjectConfig::path_enabled(self : ProjectConfig, path : String) -> Bool {
  let path = path.replace_all(old="\\", new="/")
  (
    self.include_patterns.is_empty() ||
    self.include_patterns.any(p => path.contains(p))
  ) &&
  !self.exclude_patterns.any(p => path.contains(p))
}

///|
fn ProjectConfig::operator_enabled(
  self : ProjectConfig,
  group : OperatorGroup,
) -> Bool {
  match self.operators {
    None => operator_group_default_enabled(group)
    Some(operators) => operators.contains(group)
  }
}

///|
#derive(Eq)
priv enum OutputFormat {
  Text
  JsonOutput
  JsonLines
}

///|
struct Config {
  executable : String
  format : OutputFormat
  agent : Bool
  only : Array[String]
  rerun_survivors : Bool
  from_report : String?
  retain_logs : Bool
  dir : String
  target : String?
  timeout_ms : Int32
  jobs : Int32
  fail_under : Double?
  list : Bool
  file_filters : Array[String]
  in_diff : String?
  json_report : String?
  timeout_multiplier : Double?
  iterate : Bool
  output_dir : String?
  affected : Bool
  operators : Array[OperatorGroup]?
  emit_regressions : Bool
  emit_properties : Bool
  synthesize_tests : Bool
  pbt_witness : Bool
  pbt_amplify : Int32?
  schemata : Bool
}

///|
#derive(Eq)
enum Outcome {
  Killed
  Survived
  Timeout
  Unviable
}

///|
fn outcome_name(outcome : Outcome) -> String {
  match outcome {
    Killed => "KILLED"
    Survived => "SURVIVED"
    Timeout => "TIMEOUT"
    Unviable => "UNVIABLE"
  }
}

///|
struct MutationResult {
  mutation : Mutation
  outcome : Outcome
  duration_ms : Int64
  reused : Bool
  packages : Array[String]?
  kills : Array[Kill]?
  /// PBT witness counterexample, or "none" when the harness ran its
  /// budget without falsifying (--pbt-witness survivors only)
  witness : String?
  /// why no witness was produced (effects-unknown / recursive / cfg /
  /// name-collision / nondeterministic / harness-error)
  witness_skipped : String?
  /// killed only after --pbt-amplify rewrote the property budget
  amplified : Bool?
}

///|
#derive(ToJson)
struct JsonMutation {
  context : FindingContext?
  diagnostic : Json?
  id : String
  path : String
  line : Int32
  column : Int32
  offset : Int32
  end : Int32
  group : String
  visibility : String
  original : String
  replacement : String
  outcome : String
  duration_ms : Int64
  reused : Bool
  packages : Array[String]?
  killed_by : Array[Kill]?
  attribution : String?
  witness : String?
  witness_skipped : String?
  amplified : Bool?
}

///|
#derive(Debug, ToJson)
struct JsonKillCounts {
  property : Int32
  snapshot : Int32
  doc_test : Int32
  assertion : Int32
}

///|
#derive(ToJson)
struct JsonSummary {
  killed : Int32
  survived : Int32
  timeout : Int32
  unviable : Int32
  reused : Int32
  score : Double
  kills_by_kind : JsonKillCounts
  property_only_kills : Int32
  score_public : JsonVisibilitySummary
  score_private : JsonVisibilitySummary
}

///|
/// Outcome tallies and score for one visibility bucket — the same
/// killed-over-viable rule as the headline score, restricted to that
/// bucket's mutants. Test-block mutants are counted in the headline
/// score only; they appear in neither bucket.
#derive(Debug, ToJson)
struct JsonVisibilitySummary {
  mutants : Int32
  killed : Int32
  survived : Int32
  timeout : Int32
  unviable : Int32
  score : Double
}

///|
/// A file the scanner could not parse. Skipping keeps the rest of the
/// module scannable, but mutants in that file are silently absent — the
/// report must carry them so the gap stays visible.
#derive(ToJson)
struct SkippedFile {
  path : String
  error : String
}

///|
#derive(ToJson)
struct JsonDiffSelection {
  fingerprint_algorithm : String
  fingerprint : String
  validation : String
}

///|
#derive(ToJson)
struct JsonSelection {
  id_excluded : Int32?
  version : Int32
  scope : String
  discovered : Int32
  diff_excluded : Int32
  target_inactive : Int32
  shard_excluded : Int32
  selected : Int32
  classified : Int32
  diff : Json
  shard : Json
}

///|
#derive(ToJson(fields(module_path(rename="module"))))
struct JsonReport {
  verification : String
  quality_exit_code : Int32?
  recheck : Json?
  options : Json?
  schema : Int32
  execution : String
  mutation_engine : String
  run_id : String
  diagnostics : Json
  selection : JsonSelection
  module_path : String
  mootant_version : String
  moon_version : String?
  // Explicit null distinguishes a default-target run from missing provenance.
  target : Json
  /// Mutants Moon does not compile for the selected target: reported but
  /// never classified, so they cannot distort the score.
  inactive_mutants : Int32
  /// Sorted module-relative paths contributing at least one inactive mutant.
  inactive_files : Array[String]
  baseline_duration_ms : Int64
  baseline_check_ms : Int64?
  baseline_test_ms : Int64?
  test_scope : String
  mutants : Array[JsonMutation]
  summary : JsonSummary
  skipped_files : Array[SkippedFile]
  files_version : Int32
  files : Map[String, String]?
  regressions : Array[String]
  /// live `properties/<id>.mbt` files written by --emit-properties
  properties : Array[String]?
  test_synthesis : TestSynthesis?
}

///|
#derive(Eq)
enum CommandResult {
  CommandSuccess
  CommandFailure
  CommandTimeout
}
