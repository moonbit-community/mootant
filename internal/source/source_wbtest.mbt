///|
test "utf8 boundaries cover every width" {
  let bytes = @utf8.encode("aé日😀b")
  inspect(utf8_width(bytes[0]), content="1")
  inspect(utf8_width(bytes[1]), content="2")
  inspect(utf8_width(bytes[3]), content="3")
  inspect(utf8_width(bytes[6]), content="4")
  json_inspect(source_byte_boundaries(bytes), content=[0, 1, 3, 6, 10, 11])
  inspect(source_byte_offset(source_byte_boundaries(bytes), 3), content="6")
}
