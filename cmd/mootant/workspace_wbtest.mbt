///|
async test "workspace rebuilds a lost snapshot but never replaces shared binaries" {
  let tmp = @fs.tmpdir(prefix="mootant-reset")
  defer @fs.rmdir(tmp, recursive=true)
  let reference = path_join(tmp, "reference")
  let root = path_join(tmp, "worker")
  @fs.mkdir(reference)
  @fs.mkdir(root)
  write_file(path_join(reference, "lib.mbt"), "a")
  copy_tree(reference, reference, root)
  let worker = Workspace::capture(root, reference)
  let path = path_join(root, "lib.mbt")
  write_file(path, "drifted")
  worker.apply(report_test_mutation("lib.mbt"))
  assert_eq(@fs.read_file(path).text(), "b")
  @fs.rename(root, path_join(tmp, "lost"))
  worker.reset()
  assert_eq(@fs.read_file(path).text(), "a")
  let shared = Workspace::capture(root, reference, shared_build=true)
  @fs.rename(root, path_join(tmp, "detached"))
  let restored = try {
    shared.reset()
    true
  } catch {
    _ => false
  }
  assert_false(restored)
  assert_false(@fs.exists(root))
}
