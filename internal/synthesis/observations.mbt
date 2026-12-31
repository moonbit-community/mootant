///|
/// A sample describes one observation. Probe and patch share the setup
/// verbatim. The observation may be the return value, a field or a trace.
priv struct Sample {
  setup : Array[String]
  call : String
  observe : String
  shape : Shape
}

///|
fn call_text(
  name : String,
  params : Array[(String?, Shape)],
  args : Array[String],
) -> String {
  let actual = args.mapi((i, arg) => {
    match params[i].0 {
      Some(label) => label + "=" + arg
      None => arg
    }
  })
  name + "(" + actual.join(", ") + ")"
}

///|
/// Supply only callbacks we construct locally. Count thunk evaluations or
/// record actual arguments, preserving order and repeated visits. For a
/// returned thunk we deliberately observe *before* consuming it.
fn trace_samples(
  name : String,
  params : Array[(String?, Shape)],
) -> Array[Sample] {
  let callbacks = params.filter(p => p.1 is (Thunk(_) | Mapping(_, _)))
  guard callbacks is [(_, callback)] else { return [] }
  let args = []
  for i, p in params {
    let value = match p.1 {
      Thunk(_) | Mapping(_, _) => "callback"
      Atom(Integer | Octet) => (i + 1).to_string()
      Atom(Unsigned) => (i + 1).to_string() + "U"
      Atom(t) => t.examples()[i % 2]
      Stream(_) | Sequence(_) => p.1.examples()[0]
      _ => return []
    }
    args.push(value)
  }
  let invoke = call_text(name, params, args)
  match callback {
    Thunk(t) =>
      [
        {
          setup: [
            "let calls = Ref(0)",
            "let callback = () => {",
            "  calls.val += 1",
            "  \{t.examples()[0]}",
            "}",
            "ignore(\{invoke})",
          ],
          call: invoke,
          observe: "calls.val",
          shape: Atom(Integer),
        },
      ]
    Mapping(input, output) => {
      let returns = if output is Boolean {
        ["true", "false"]
      } else if input is Integer && output is Integer {
        ["x"]
      } else {
        [output.examples()[0]]
      }
      let input_ty = match input {
        Integer => "Int32"
        Unsigned => "UInt32"
        Octet => "Byte"
        Boolean => "Bool"
        Text => "String"
      }
      returns.map(result => {
        let setup = [
          "let seen = []",
          "let callback = (x : \{input_ty}) => {",
          "  seen.push(x)",
          "  \{result}",
          "}",
          "ignore(\{invoke})",
        ]
        { setup, call: invoke, observe: "seen", shape: Sequence(input), }
      })
    }
    _ => []
  }
}

///|
fn value_samples(
  name : String,
  params : Array[(String?, Shape)],
  result : Shape,
  witnesses : Array[String],
  boundaries : Array[Int32],
  hints : Array[Hint],
  raises : Bool,
) -> Array[Sample] {
  let observations = []
  for args in samples(params.map(p => p.1), witnesses, boundaries, hints) {
    let call = call_text(name, params, args)
    if raises {
      guard result is Atom(t) else { return [] }
      observations.push(Sample::{
        setup: ["let result = Some(\{call}) catch { _ => None }"],
        call,
        observe: "result",
        shape: Optional(t),
      })
      continue
    }
    match result {
      Record(fields) => {
        guard !fields.is_empty() && fields.length() <= 8 else { return [] }
        for (field, ty) in fields {
          guard identifier(field) else { return [] }
          let expr = call + "." + field
          observations.push(Sample::{
            setup: [],
            call: expr,
            observe: expr,
            shape: Atom(ty),
          })
        }
      }
      _ =>
        observations.push(Sample::{
          setup: [],
          call,
          observe: call,
          shape: result,
        })
    }
  }
  observations
}
