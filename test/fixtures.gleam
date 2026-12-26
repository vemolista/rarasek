import filepath
import gleam/dict
import gleam/list
import gleam/string
import shellout
import simplifile
import temporary
import tom

/// Copies the fixture project at `fixture_path` into a fresh temporary
/// directory and calls `run` with that directory.
///
/// Local path dependencies in the fixture are rewritten to absolute paths so
/// they keep pointing at the same locations after the copy. This lets fixtures
/// live inside this repository while tests run them from a temporary directory.
pub fn with_project(
  fixture_path fixture_path: String,
  run run: fn(String) -> a,
) -> a {
  let assert Ok(fixture_root) = simplifile.resolve(fixture_path)

  let assert Ok(result) =
    temporary.create(temporary.directory(), fn(root_dir) {
      let assert Ok(_) =
        simplifile.copy_directory(at: fixture_root, to: root_dir)

      // Reuse the already-downloaded root dependencies instead of asking Hex
      // for versions and packages again in every test copy.
      let _ = simplifile.delete(filepath.join(root_dir, "build"))
      let assert Ok(packages_dir) = simplifile.resolve("./build/packages")
      let assert Ok(_) =
        simplifile.copy_directory(
          at: packages_dir,
          to: filepath.join(root_dir, "build/packages"),
        )

      rewrite_project_files(root_dir, fixture_root)

      run(root_dir)
    })

  result
}

/// Runs the root project's compiled rarasek CLI with `project_dir` as cwd.
pub fn run_rarasek(
  project_dir: String,
  arguments: List(String),
) -> Result(String, #(Int, String)) {
  let assert Ok(build_root) = simplifile.resolve("./build/dev/erlang")
  let assert Ok(packages) = simplifile.read_directory(build_root)
  let code_paths =
    list.flat_map(packages, fn(package) {
      let ebin = filepath.join(filepath.join(build_root, package), "ebin")
      ["-pa", ebin]
    })

  shellout.command(
    "erl",
    with: list.append(code_paths, [
      "-eval",
      "rarasek@@main:run(rarasek)",
      "-noshell",
      "-extra",
      ..arguments
    ]),
    in: project_dir,
    opt: [],
  )
}

fn rewrite_project_files(root_dir: String, fixture_root: String) {
  ["gleam.toml", "manifest.toml"]
  |> list.each(fn(name) {
    let path = filepath.join(root_dir, name)
    let assert Ok(contents) = simplifile.read(path)
    let rewritten = rewrite_path_dependencies(contents, fixture_root)
    let assert Ok(_) = simplifile.write(to: path, contents: rewritten)
  })
}

fn rewrite_path_dependencies(contents: String, fixture_root: String) -> String {
  let assert Ok(parsed) = tom.parse(contents)

  parsed
  |> dict.to_list
  |> find_paths_in_entries
  |> list.unique
  |> list.fold(contents, fn(rewritten, path) {
    let absolute_path = absolute_path(fixture_root, path)
    rewritten
    |> string.replace("\"" <> path <> "\"", "\"" <> absolute_path <> "\"")
    |> string.replace("'" <> path <> "'", "'" <> absolute_path <> "'")
  })
}

fn absolute_path(fixture_root: String, path: String) -> String {
  let path = case filepath.is_absolute(path) {
    True -> path
    False -> filepath.join(fixture_root, path)
  }

  let assert Ok(resolved) = simplifile.resolve(path)
  resolved
}

fn find_paths_in_entries(entries: List(#(String, tom.Toml))) -> List(String) {
  list.flat_map(entries, fn(entry) {
    let #(key, value) = entry

    case key, value {
      "path", tom.String(path) -> [path]
      _, _ -> find_paths(value)
    }
  })
}

fn find_paths(value: tom.Toml) -> List(String) {
  case value {
    tom.Table(fields) | tom.InlineTable(fields) ->
      fields |> dict.to_list |> find_paths_in_entries

    tom.Array(values) -> list.flat_map(values, find_paths)

    tom.ArrayOfTables(tables) ->
      list.flat_map(tables, fn(fields) {
        fields |> dict.to_list |> find_paths_in_entries
      })

    _ -> []
  }
}
