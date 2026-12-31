///|
/// The list is a plan, never a completed report. No output directory,
/// baseline, verdicts or score. An explicit --json may export the plan.
async fn emit_list(
  root : String,
  config : Config,
  log : RunJournal,
  listed : Array[Mutation],
  inactive : Array[Mutation],
  blocks : Array[SkippedBlock],
  skipped : Array[SkippedFile],
  selection : JsonSelection,
  options : Json,
) -> Unit {
  if config.format == Text {
    for m in listed {
      println(
        "\{describe_mutation(m)} [\{visibility_name(m.visibility)}] [\{operator_group_name(m.group)}] [\{mutation_id(m)}]",
      )
    }
    for block in blocks {
      println("  \{block.path}:\{block.line} (skipped)")
    }
    if config.target is Some(target) {
      println(
        "Target \{target}: \{inactive.length()} target-inactive mutation(s) not listed",
      )
      for file in unique_sorted_paths(inactive) {
        println("  target-inactive: \{file}")
      }
    }
    if config.json_report is None {
      return
    }
  }
  let rows = listed.map(m => {
    Json::object({
      "id": Json(mutation_id(m)),
      "path": Json(m.path),
      "line": Json(m.line),
      "column": Json(m.column),
      "offset": Json(m.start),
      "end": Json(m.end),
      "group": Json(operator_group_name(m.group)),
      "visibility": Json(visibility_name(m.visibility)),
      "original": Json(m.original),
      "replacement": Json(m.replacement),
    })
  })
  let fields : Map[String, Json] = {
    "event": "list",
    "execution": "listed",
    "run_id": Json(log.id),
    "module": Json(root),
    "target": nullable(config.target),
    "options": options,
    "selection": Json(selection),
    "verification": "not_run",
    "inactive_files": Json(unique_sorted_paths(inactive)),
    "skipped_files": Json(skipped),
    "skipped_blocks": Json(
      blocks.map(b => {
        Json::object({ "path": Json(b.path), "line": Json(b.line) })
      }),
    ),
    "mutants": Json(rows),
  }
  let doc = Json::object(fields)
  if config.json_report is Some(path) {
    write_document(path, doc)
  }
  match config.format {
    Text => ()
    JsonOutput => emit_json(doc)
    JsonLines => {
      for row in rows {
        emit_json(
          Json::object({
            "event": "candidate",
            "run_id": Json(log.id),
            "mutant": row,
          }),
        )
      }
      fields.remove("mutants")
      emit_json(doc)
    }
  }
}

///|
fn selection_info(
  discovered : Int32,
  diff_excluded : Int32,
  diff : JsonDiffSelection?,
  targeted : Bool,
  active : Int32,
  inactive : Int32,
  classified : Int32,
) -> JsonSelection {
  {
    version: 1,
    scope: if targeted {
      "ids"
    } else if diff is Some(_) {
      "diff"
    } else {
      "configured"
    },
    discovered,
    diff_excluded,
    diff: nullable(diff),
    id_excluded: if targeted {
      Some(discovered - active - inactive)
    } else {
      None
    },
    target_inactive: inactive,
    shard_excluded: 0,
    shard: Json::null(),
    selected: active,
    classified,
  }
}

///|
fn selection_options(config : Config, project : ProjectConfig) -> Json {
  let operators : Array[OperatorGroup] = project.operators.unwrap_or([
    Comparison,
    Boolean,
    Arithmetic,
    Literal,
    Condition,
  ])
  Json::object({
    "files": Json(config.file_filters),
    "operators": Json(operators.map(operator_group_name)),
    "include": Json(project.include_patterns),
    "exclude": Json(project.exclude_patterns),
    "in_diff": nullable(config.in_diff),
    "only": Json(config.only),
    "rerun_survivors": Json(config.rerun_survivors),
    "timeout_ms": Json(config.timeout_ms),
    "timeout_multiplier": nullable(config.timeout_multiplier),
    "affected": Json(config.affected),
    "pbt_witness": Json(config.pbt_witness),
    "synthesize_tests": Json(config.synthesize_tests),
    "pbt_amplify": nullable(config.pbt_amplify),
    "fail_under": nullable(config.fail_under),
  })
}
