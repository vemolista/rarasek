import filepath
import gleam/dict.{type Dict}
import gleam/list
import gleam/result
import gleam/string
import rarasek/config
import rarasek/error
import simplifile
import tom

pub type Project {
  Project(
    root: String,
    gleam_toml_path: String,
    gleam_toml: ParsedToml,
    manifest_toml_path: String,
    manifest_toml: ParsedToml,
    config: config.Config,
  )
}

pub opaque type ParsedToml {
  ParsedToml(source: String, content: Dict(String, tom.Toml))
}

pub type AlsoCopyEntry {
  AlsoCopyFile(path: String)
  AlsoCopyDirectory(path: String)
}

pub type CopyOperation {
  CopyFile(from: String, to: String)
  CopyDirectory(from: String, to: String)
  CopyDirectoryIfExists(from: String, to: String)
}

/// Returns the directory rarasek copies the project to for mutation runs.
pub fn mutation_project_path(project: Project) -> String {
  filepath.join(project.root, ".rarasek")
}

/// Pure: plans which project paths are copied where for a mutation run.
///
/// Includes `build/packages` if present so mutation runs can reuse downloaded
/// dependencies.
pub fn copy_plan(
  root root: String,
  target target: String,
  also_copy also_copy: List(AlsoCopyEntry),
) -> List(CopyOperation) {
  let base_ops = [
    CopyDirectory(
      from: filepath.join(root, "src"),
      to: filepath.join(target, "src"),
    ),
    CopyDirectory(
      from: filepath.join(root, "test"),
      to: filepath.join(target, "test"),
    ),
    CopyFile(
      from: filepath.join(root, "gleam.toml"),
      to: filepath.join(target, "gleam.toml"),
    ),
    CopyFile(
      from: filepath.join(root, "manifest.toml"),
      to: filepath.join(target, "manifest.toml"),
    ),
    CopyDirectoryIfExists(
      from: filepath.join(root, "build/packages"),
      to: filepath.join(target, "build/packages"),
    ),
  ]

  let additional_ops =
    list.map(also_copy, fn(entry) {
      case entry {
        AlsoCopyFile(path) ->
          CopyFile(
            from: filepath.join(root, path),
            to: filepath.join(target, path),
          )
        AlsoCopyDirectory(path) ->
          CopyDirectory(
            from: filepath.join(root, path),
            to: filepath.join(target, path),
          )
      }
    })

  list.append(base_ops, additional_ops)
}

/// Pure: rewrites local path dependencies in the given TOML source strings.
///
/// `root` is the project root and `target` is the directory the project will
/// be copied to. Both should be absolute paths.
pub fn rewrite_dependency_paths(
  root root: String,
  target target: String,
  gleam_toml_source gleam_toml_source: String,
  manifest_toml_source manifest_toml_source: String,
) -> Result(#(String, String), error.RarasekError) {
  use gleam_toml <- result.try(parse_toml(
    path: filepath.join(root, "gleam.toml"),
    content: gleam_toml_source,
  ))
  use manifest_toml <- result.try(parse_toml(
    path: filepath.join(root, "manifest.toml"),
    content: manifest_toml_source,
  ))

  rewrite_parsed_dependencies(
    root: root,
    target: target,
    gleam_toml: gleam_toml,
    manifest_toml: manifest_toml,
  )
}

/// Pure: rewrites every local path dependency in `gleam.toml` and
/// `manifest.toml` so that it still points to the same package after the
/// project has been copied into `copy_path`.
///
/// Returns the rewritten `gleam.toml` and `manifest.toml` contents.
pub fn rewrite_relative_dependencies(
  project project: Project,
  target copy_path: String,
) -> Result(#(String, String), error.RarasekError) {
  rewrite_parsed_dependencies(
    root: project.root,
    target: copy_path,
    gleam_toml: project.gleam_toml,
    manifest_toml: project.manifest_toml,
  )
}

fn rewrite_parsed_dependencies(
  root root: String,
  target copy_path: String,
  gleam_toml gleam_toml: ParsedToml,
  manifest_toml manifest_toml: ParsedToml,
) -> Result(#(String, String), error.RarasekError) {
  use gleam_toml <- result.try(rewrite_path_dependencies(
    content: gleam_toml,
    find_path_dependencies: find_gleam_toml_path_dependencies,
    root: root,
    target: copy_path,
  ))

  use manifest_toml <- result.try(rewrite_path_dependencies(
    content: manifest_toml,
    find_path_dependencies: find_manifest_toml_path_dependencies,
    root: root,
    target: copy_path,
  ))

  Ok(#(gleam_toml, manifest_toml))
}

fn rewrite_path_dependencies(
  content content: ParsedToml,
  find_path_dependencies find_path_dependencies: fn(ParsedToml) -> List(String),
  root root: String,
  target copy_path: String,
) -> Result(String, error.RarasekError) {
  list.try_fold(
    over: find_path_dependencies(content),
    from: content.source,
    with: fn(rewritten, path) {
      let dependency_root = case filepath.is_absolute(path) {
        True -> path
        False -> filepath.join(root, path)
      }

      use new_path <- result.try(
        get_path(from: copy_path, to: dependency_root)
        |> result.map_error(fn(_) { error.CannotRewritePathDependencies(path:) }),
      )

      Ok(
        rewritten
        |> string.replace("\"" <> path <> "\"", "\"" <> new_path <> "\"")
        |> string.replace("'" <> path <> "'", "'" <> new_path <> "'"),
      )
    },
  )
}

fn find_gleam_toml_path_dependencies(parsed: ParsedToml) -> List(String) {
  let parsed = parsed.content
  let dependencies =
    tom.get_table(parsed, ["dependencies"])
    |> result.unwrap(dict.new())

  // `dev_dependencies` is the canonical spelling. Gleam still accepts the
  // legacy hyphenated `dev-dependencies`, which older projects use.
  let dev_dependencies =
    tom.get_table(parsed, ["dev_dependencies"])
    |> result.unwrap(dict.new())

  let hyphenated_dev_dependencies =
    tom.get_table(parsed, ["dev-dependencies"])
    |> result.unwrap(dict.new())

  [dependencies, dev_dependencies, hyphenated_dev_dependencies]
  |> list.flat_map(dict.values)
  |> list.filter_map(dependency_path)
  |> list.unique
}

fn find_manifest_toml_path_dependencies(parsed: ParsedToml) -> List(String) {
  let parsed = parsed.content
  let packages =
    tom.get_array(parsed, ["packages"])
    |> result.unwrap([])

  let requirements =
    tom.get_table(parsed, ["requirements"])
    |> result.unwrap(dict.new())

  list.append(packages, dict.values(requirements))
  |> list.filter_map(dependency_path)
  |> list.unique
}

/// Returns the `path` of a local dependency.
///
/// This works for dependency entries in both `gleam.toml` and entries in
/// `manifest.toml`.
fn dependency_path(dependency: tom.Toml) -> Result(String, Nil) {
  let fields = case dependency {
    tom.Table(fields) | tom.InlineTable(fields) -> fields
    _ -> dict.new()
  }

  case dict.get(fields, "path") {
    Ok(tom.String(path)) -> Ok(path)
    _ -> Error(Nil)
  }
}

/// Returns a path to `target` relative to `start`.
///
/// Both paths are expanded lexically; neither needs to exist.
fn get_path(from start: String, to target: String) -> Result(String, Nil) {
  use start <- result.try(filepath.expand(start))
  use target <- result.try(filepath.expand(target))

  let #(up, down) =
    split_at_common_root(filepath.split(start), filepath.split(target))

  case up, down {
    [], [] -> Ok(".")
    _, _ ->
      up
      |> list.map(fn(_) { ".." })
      |> list.append(down)
      |> string.join("/")
      |> Ok
  }
}

fn split_at_common_root(
  start: List(String),
  target: List(String),
) -> #(List(String), List(String)) {
  case start, target {
    [a, ..start], [b, ..target] if a == b -> split_at_common_root(start, target)
    _, _ -> #(start, target)
  }
}

// Returns the path to the project's root.
//
// > ⚠️ This assumes that this is only ever run inside a Gleam's project and
// > sooner or later it will reach a `gleam.toml` file.
// > Otherwise this will end up in an infinite loop, I think.
//
// Credit: birdie by giacomocavalieri
// https://github.com/giacomocavalieri/birdie/blob/4523e5760d227706af1639d3deb6c80fff4b8c3f/src/birdie/internal/project.gleam#L6-L23
pub fn find_root() -> Result(String, error.RarasekError) {
  do_find_root(".")
  |> result.map_error(fn(reason) { error.CannotFindProjectRoot(reason:) })
}

fn do_find_root(path: String) -> Result(String, simplifile.FileError) {
  let manifest = filepath.join(path, "gleam.toml")
  case simplifile.is_file(manifest) {
    Ok(True) -> Ok(path)
    Ok(False) -> do_find_root(filepath.join(path, ".."))
    Error(reason) -> Error(reason)
  }
}

/// Loads and validates the Gleam project rooted at `root`.
///
/// The project must contain `gleam.toml` and `manifest.toml` with valid TOML,
/// as well as the `src` and `test` directories.
pub fn load(root: String) -> Result(Project, error.RarasekError) {
  use root <- result.try(
    simplifile.resolve(root)
    |> result.map_error(fn(reason) { error.CannotFindProjectRoot(reason:) }),
  )

  let gleam_toml_path = filepath.join(root, "gleam.toml")
  let manifest_toml_path = filepath.join(root, "manifest.toml")

  use gleam_toml <- result.try(read_project_file(gleam_toml_path))
  use gleam_toml <- result.try(parse_toml(
    path: gleam_toml_path,
    content: gleam_toml,
  ))

  use project_config <- result.try(
    config.from_gleam_toml(gleam_toml.content)
    |> result.map_error(fn(reason) {
      error.InvalidConfig(path: gleam_toml_path, reason:)
    }),
  )

  use manifest_toml <- result.try(read_project_file(manifest_toml_path))
  use manifest_toml <- result.try(parse_toml(
    path: manifest_toml_path,
    content: manifest_toml,
  ))

  use _ <- result.try(require_project_directory(filepath.join(root, "src")))
  use _ <- result.try(require_project_directory(filepath.join(root, "test")))

  Ok(Project(
    root:,
    gleam_toml_path:,
    gleam_toml:,
    manifest_toml_path:,
    manifest_toml:,
    config: project_config,
  ))
}

fn read_project_file(path: String) -> Result(String, error.RarasekError) {
  simplifile.read(path)
  |> result.map_error(fn(reason) { error.CannotReadProjectFile(path:, reason:) })
}

fn parse_toml(
  path path: String,
  content content: String,
) -> Result(ParsedToml, error.RarasekError) {
  use parsed <- result.try(
    tom.parse(content)
    |> result.map_error(fn(reason) { error.CannotParseToml(path:, reason:) }),
  )

  Ok(ParsedToml(source: content, content: parsed))
}

fn require_project_directory(path: String) -> Result(Nil, error.RarasekError) {
  use is_directory <- result.try(
    simplifile.is_directory(path)
    |> result.map_error(fn(reason) {
      error.CannotCheckProjectDirectory(path:, reason:)
    }),
  )

  case is_directory {
    True -> Ok(Nil)
    False -> Error(error.CannotFindProjectDirectory(path:))
  }
}

/// Sets up the mutation project copy and returns its path.
///
/// Removes any stale copy, copies the project files according to
/// [`copy_plan`], and writes `gleam.toml` and `manifest.toml` with their local
/// path dependencies rewritten to point at the same packages.
pub fn setup_for_mutation(
  project: Project,
) -> Result(String, error.RarasekError) {
  let target_dir = mutation_project_path(project)

  use #(gleam_toml, manifest_toml) <- result.try(rewrite_relative_dependencies(
    project:,
    target: target_dir,
  ))

  use classified <- result.try(classify_also_copy(
    root: project.root,
    target_dir: target_dir,
    also_copy: project.config.also_copy,
  ))

  let plan =
    copy_plan(root: project.root, target: target_dir, also_copy: classified)

  use _ <- result.try(delete_stale_target(target_dir))
  use _ <- result.try(create_target(target_dir))
  use _ <- result.try(execute_copy_plan(plan, target_dir))

  use _ <- result.try(write_rewritten_file(
    path: filepath.join(target_dir, "gleam.toml"),
    contents: gleam_toml,
  ))
  use _ <- result.try(write_rewritten_file(
    path: filepath.join(target_dir, "manifest.toml"),
    contents: manifest_toml,
  ))

  Ok(target_dir)
}

fn classify_also_copy(
  root root: String,
  target_dir target_dir: String,
  also_copy also_copy: List(String),
) -> Result(List(AlsoCopyEntry), error.RarasekError) {
  list.try_map(also_copy, fn(relative_path) {
    let source_path = filepath.join(root, relative_path)
    case simplifile.is_directory(source_path) {
      Ok(True) -> Ok(AlsoCopyDirectory(path: relative_path))
      Ok(False) -> Ok(AlsoCopyFile(path: relative_path))
      Error(reason) ->
        Error(error.CannotSetupMutationProject(
          target_directory: target_dir,
          reason: reason,
          detail: "Cannot copy additional path " <> relative_path,
        ))
    }
  })
}

fn delete_stale_target(target_dir: String) -> Result(Nil, error.RarasekError) {
  // TODO: Probably can be smarter here rather than throwing the whole dir away?
  case simplifile.delete(target_dir) {
    Ok(_) | Error(simplifile.Enoent) -> Ok(Nil)
    Error(reason) ->
      Error(error.CannotSetupMutationProject(
        target_directory: target_dir,
        reason: reason,
        detail: "Cannot delete stale .rarasek folder",
      ))
  }
}

fn create_target(target_dir: String) -> Result(Nil, error.RarasekError) {
  simplifile.create_directory_all(target_dir)
  |> result.map_error(fn(reason) {
    error.CannotSetupMutationProject(
      target_directory: target_dir,
      reason: reason,
      detail: "Cannot create target directory",
    )
  })
}

fn execute_copy_plan(
  plan: List(CopyOperation),
  target_dir: String,
) -> Result(Nil, error.RarasekError) {
  list.try_each(plan, fn(operation) {
    let copy_result = case operation {
      CopyDirectory(from:, to:) -> simplifile.copy_directory(at: from, to: to)
      CopyDirectoryIfExists(from:, to:) ->
        case simplifile.is_directory(from) {
          Ok(True) -> simplifile.copy_directory(at: from, to: to)
          Ok(False) | Error(_) -> Ok(Nil)
        }
      CopyFile(from:, to:) -> {
        use _ <- result.try(
          simplifile.create_directory_all(filepath.directory_name(to)),
        )
        simplifile.copy_file(at: from, to: to)
      }
    }

    copy_result
    |> result.map_error(fn(reason) {
      error.CannotSetupMutationProject(
        target_directory: target_dir,
        reason: reason,
        detail: copy_operation_detail(operation),
      )
    })
  })
}

fn copy_operation_detail(operation: CopyOperation) -> String {
  case operation {
    CopyFile(from:, to:)
    | CopyDirectory(from:, to:)
    | CopyDirectoryIfExists(from:, to:) ->
      "Cannot copy " <> from <> " to " <> to
  }
}

fn write_rewritten_file(
  path path: String,
  contents contents: String,
) -> Result(Nil, error.RarasekError) {
  simplifile.write(to: path, contents:)
  |> result.map_error(fn(reason) {
    error.CannotWriteRewrittenPathDependencies(path:, reason:)
  })
}
