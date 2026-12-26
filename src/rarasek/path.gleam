import filepath
import gleam/list
import gleam/result
import gleam/string

pub fn relative_to_src(path: String) -> String {
  let parts = string.split(path, on: "/src/")
  case parts {
    [_, ..] -> "src/" <> result.unwrap(list.last(parts), or: "")
    _ -> path
  }
}

pub fn relative_to_directory(path: String, directory: String) -> String {
  let relative_segments =
    drop_path_prefix(filepath.split(path), filepath.split(directory))

  string.join(relative_segments, "/")
}

fn drop_path_prefix(path: List(String), prefix: List(String)) -> List(String) {
  case path, prefix {
    [segment, ..path_rest], [expected, ..prefix_rest] if segment == expected ->
      drop_path_prefix(path_rest, prefix_rest)
    _, _ -> path
  }
}

/// Returns a path to `target` relative to `start`.
///
/// Both paths are expanded lexically; neither needs to exist.
pub fn get_path(from start: String, to target: String) -> Result(String, Nil) {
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
