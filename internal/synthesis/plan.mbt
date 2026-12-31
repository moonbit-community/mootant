///|
/// A plan owns the ordered set of calls and its observation protocol. The
/// caller runs the same small test on the original and its surviving edits.
pub struct Plan {
  probe_name : String
  probe : String
  priv samples : Array[Sample]
  priv prefix : String
}

///|
pub fn Plan::new(
  token : String,
  name : String,
  params : Array[(String?, Shape)],
  result : Shape,
  witnesses~ : Array[String] = [],
  boundaries~ : Array[Int32] = [],
  hints~ : Array[Hint] = [],
  raises~ : Bool = false,
) -> Plan? {
  guard identifier(token) && identifier(name) && params.length() <= 8 else {
    return None
  }
  for (label, _) in params {
    if label is Some(s) && !identifier(s) {
      return None
    }
  }
  let samples = if params.any(p => p.1 is (Thunk(_) | Mapping(_, _))) {
    trace_samples(name, params)
  } else {
    value_samples(name, params, result, witnesses, boundaries, hints, raises)
  }
  guard !samples.is_empty() else { return None }
  let probe_name = "mootant probe \{token}"
  let prefix = "mootant:\{token}:"
  let buf = StringBuilder()
  buf.write_string("///|\ntest \"\{probe_name}\" {\n")
  for i, sample in samples {
    guard sample.shape.encode(sample.observe) is Some(value) else {
      return None
    }
    if !sample.setup.is_empty() {
      buf.write_string("  ({\n")
      for line in sample.setup {
        buf.write_string("    \{line}\n")
      }
    }
    buf.write_string("  println(\"\{prefix}\{i}=\" + \{value}.stringify())\n")
    if !sample.setup.is_empty() {
      buf.write_string("  })\n")
    }
  }
  buf.write_string("}\n")
  Some({ probe_name, probe: buf.to_string(), samples, prefix, })
}

///|
struct Observations {
  prefix : String
  values : Array[String]
}

///|
/// Fail closed on missing, duplicated or malformed probe output. Validate
/// and re-encode every value before it can become an assertion literal.
pub fn Plan::read(self : Plan, output : String) -> Observations? {
  let values = []
  for raw in output.split("\n") {
    let line = raw.trim()
    guard line.has_prefix(self.prefix) else { continue }
    let marker = self.prefix + values.length().to_string() + "="
    guard values.length() < self.samples.length() &&
      line.has_prefix(marker) &&
      line.length() <= 2048 else {
      return None
    }
    let value = @json.parse(line[marker.length():].to_owned()) catch {
      _ => return None
    }
    guard self.samples[values.length()].shape.literal(value) is Some(literal) else {
      return None
    }
    values.push(literal)
  }
  guard values.length() == self.samples.length() else { return None }
  Some({ prefix: self.prefix, values, })
}

///|
pub struct Candidate {
  call : String
  expected : String
  ids : Array[String]
  priv sample : Sample
}

///|
/// Greedy set cover. Prefer the first sample on ties, so a shared shrunk
/// witness wins over a larger synthetic example with the same coverage.
pub fn Plan::select(
  self : Plan,
  original : Observations,
  mutants : Map[String, Observations],
) -> Array[Candidate] {
  guard original.prefix == self.prefix &&
    original.values.length() == self.samples.length() else {
    return []
  }
  let remaining = mutants.keys().collect()
  let candidates = []
  while !remaining.is_empty() {
    let mut best = 0
    let mut covered = []
    for i, expected in original.values {
      let ids = remaining.filter(id => {
        let obs = mutants[id]
        obs.prefix == self.prefix &&
        obs.values.length() == self.samples.length() &&
        obs.values[i] != expected
      })
      if ids.length() > covered.length() {
        best = i
        covered = ids
      }
    }
    guard !covered.is_empty() else { break }
    candidates.push({
      call: self.samples[best].call,
      sample: self.samples[best],
      expected: original.values[best],
      ids: covered,
    })
    let selected = Map(covered.map(id => (id, true)))
    remaining.retain(id => !selected.contains(id))
  }
  candidates
}
