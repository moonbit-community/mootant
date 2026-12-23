///|
fn mutation_score(killed : Int32, survived : Int32, timeout : Int32) -> Double {
  let viable = killed + survived + timeout
  if viable == 0 {
    100.0
  } else {
    killed.to_double() * 100.0 / viable.to_double()
  }
}

///|
/// A tally is an immutable value. All visibility buckets use the same
/// transition, and the score is derived only after the last observation.
priv struct Tally {
  killed : Int32
  survived : Int32
  timeout : Int32
  unviable : Int32
}

///|
let empty_tally : Tally = { killed: 0, survived: 0, timeout: 0, unviable: 0, }

///|
fn Tally::add(self : Tally, outcome : Outcome) -> Tally {
  match outcome {
    Killed => { ..self, killed: self.killed + 1, }
    Survived => { ..self, survived: self.survived + 1, }
    Timeout => { ..self, timeout: self.timeout + 1, }
    Unviable => { ..self, unviable: self.unviable + 1, }
  }
}

///|
fn Tally::finish(self : Tally) -> JsonVisibilitySummary {
  let { killed, survived, timeout, unviable, } = self
  {
    mutants: killed + survived + timeout + unviable,
    killed,
    survived,
    timeout,
    unviable,
    score: mutation_score(killed, survived, timeout),
  }
}

///|
/// Derive the final summary after survivor analysis. Test-block edits only
/// contribute to the headline tally.
fn summarize(results : Array[MutationResult]) -> JsonSummary {
  let mut total = empty_tally
  let mut public = empty_tally
  let mut private = empty_tally
  let mut reused = 0
  for result in results {
    total = total.add(result.outcome)
    if result.reused {
      reused += 1
    }
    match result.mutation.visibility {
      Public => public = public.add(result.outcome)
      Private => private = private.add(result.outcome)
      Test => ()
    }
  }
  let { killed, survived, timeout, unviable, score, .. } = total.finish()
  let (kills_by_kind, property_only_kills) = kill_counts(results)
  {
    killed,
    survived,
    timeout,
    unviable,
    score,
    reused,
    kills_by_kind,
    property_only_kills,
    score_public: public.finish(),
    score_private: private.finish(),
  }
}

///|
/// Per-kind tallies over every recorded kill, plus the headline PBT
/// metric: mutants whose entire kill attribution is property tests —
/// mutants only QuickCheck could have caught.
fn kill_counts(results : Array[MutationResult]) -> (JsonKillCounts, Int32) {
  let mut property = 0
  let mut snapshot = 0
  let mut doc_test = 0
  let mut assertion = 0
  let mut property_only = 0
  for result in results {
    guard result.outcome == Killed else { continue }
    match result.kills {
      Some(kills) => {
        let mut saw_other = false
        for kill in kills {
          match kill.kind {
            Property => property = property + 1
            Snapshot => {
              snapshot = snapshot + 1
              saw_other = true
            }
            DocTest => {
              doc_test = doc_test + 1
              saw_other = true
            }
            Assertion => {
              assertion = assertion + 1
              saw_other = true
            }
          }
        }
        if kills.length() > 0 && !saw_other {
          property_only = property_only + 1
        }
      }
      None => ()
    }
  }
  ({ property, snapshot, doc_test, assertion, }, property_only)
}
