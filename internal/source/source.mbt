///|
/// One consistent view of a source revision. Keep parser offsets and the
/// bytes they address together. Reparse after any edit.
pub struct Parsed {
  bytes : Bytes
  boundaries : Array[Int32]
  impls : Array[@syntax.Impl]
}

///|
pub fn parse(path : String, text : String) -> Parsed raise {
  let (impls, reports) = @parser.parse_string(text, name=path)
  guard reports.is_empty() else {
    fail(
      "parser failed for \{path}: \{reports.length()} diagnostic(s); refusing lexical fallback",
    )
  }
  let bytes = @utf8.encode(text)
  { bytes, boundaries: source_byte_boundaries(bytes), impls: impls.to_array(), }
}

///|
/// For unary expressions the parser's operator location covers the operand
/// too. Only the operator's own scalar width belongs to the edit.
pub fn unary_end(loc : @basic.Location, name : String) -> Int32 {
  loc.start.cnum + name.char_length()
}

///|
/// Parser locations use Unicode-scalar offsets in the default lexer mode.
/// Mutation application, however, slices UTF-8 bytes. Build an explicit
/// boundary table once so parser locations are never confused with bytes.
fn utf8_width(byte : Byte) -> Int32 {
  let value = byte.to_int()
  if value < 0x80 {
    1
  } else if value < 0xE0 {
    2
  } else if value < 0xF0 {
    3
  } else {
    4
  }
}

///|
pub fn source_byte_boundaries(bytes : Bytes) -> Array[Int32] {
  let boundaries : Array[Int32] = [0]
  let mut byte_index = 0
  while byte_index < bytes.length() {
    let width = utf8_width(bytes[byte_index])
    if byte_index + width > bytes.length() {
      panic()
    }
    byte_index = byte_index + width
    boundaries.push(byte_index)
  }
  boundaries
}

///|
pub fn source_byte_offset(
  boundaries : Array[Int32],
  scalar_offset : Int32,
) -> Int32 {
  if scalar_offset < 0 || scalar_offset >= boundaries.length() {
    panic()
  }
  boundaries[scalar_offset]
}

///|
/// Byte span of an AST location in `boundaries` terms.
pub fn loc_bytes(
  boundaries : Array[Int32],
  loc : @basic.Location,
) -> (Int32, Int32) {
  (
    source_byte_offset(boundaries, loc.start.cnum),
    source_byte_offset(boundaries, loc.end.cnum),
  )
}
