///|
/// The only mutable snapshot for a workspace. A pooled worker can rebuild
/// from its own reference, except while its binaries are shared with peers.
priv struct Workspace {
  root : String
  reference : String
  shared_build : Bool
  mut manifest : WorkspaceManifest
}

///|
async fn Workspace::capture(
  root : String,
  reference : String,
  shared_build~ : Bool = false,
) -> Workspace {
  { root, reference, shared_build, manifest: snapshot_workspace(root), }
}

///|
async fn Workspace::rebuild(self : Workspace) -> Unit {
  guard !self.shared_build else {
    fail("cannot reset \{self.root} while its test binaries are shared")
  }
  self.manifest = rebuild_workspace(self.root, self.reference)
}

///|
async fn Workspace::reset(self : Workspace) -> Unit {
  sweep_workspace(self.root, self.reference, self.manifest) catch {
    _ => self.rebuild()
  }
}

///|
/// A failed read or span check indicates a drifted worker. Retry exactly
/// once against the pristine reference before propagating the error.
async fn Workspace::apply(self : Workspace, mutation : Mutation) -> Unit {
  let path = path_join(self.root, mutation.path)
  let edit = () => apply_mutation(@fs.read_file(path).text(), mutation)
  let text = edit() catch {
    _ => {
      self.rebuild()
      edit()
    }
  }
  @fs.write_file(path, text)
}
