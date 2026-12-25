import filepath
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/result
import gleam/time/duration
import tom

pub type Config {
  Config(
    timeout: duration.Duration,
    exclude_globs: List(String),
    also_copy: List(String),
  )
}

pub fn default_timeout() -> duration.Duration {
  duration.seconds(30)
}

pub fn default() -> Config {
  Config(timeout: default_timeout(), exclude_globs: [], also_copy: [])
}

/// Reads rarasek configuration from a parsed `gleam.toml` document.
///
/// Options live under `[tool.rarasek]`. Unknown options are ignored.
pub fn from_gleam_toml(
  document: Dict(String, tom.Toml),
) -> Result(Config, String) {
  let table = case tom.get_table(document, ["tool", "rarasek"]) {
    Ok(table) -> Ok(table)
    Error(tom.NotFound(_)) -> Ok(dict.new())
    Error(tom.WrongType(_, _, _)) -> Error("[tool.rarasek] must be a table")
  }
  use table <- result.try(table)

  use timeout <- result.try(case tom.get_int(table, ["timeout_seconds"]) {
    Ok(seconds) if seconds > 0 -> Ok(duration.seconds(seconds))
    Ok(seconds) ->
      Error(
        "timeout_seconds must be a positive integer, got "
        <> int.to_string(seconds),
      )
    Error(tom.NotFound(_)) -> Ok(default_timeout())
    Error(tom.WrongType(_, expected:, got:)) ->
      Error("timeout_seconds must be " <> expected <> ", got " <> got)
  })

  use exclude_globs <- result.try(parse_string_array(table, "exclude_globs"))

  use also_copy <- result.try(parse_string_array(table, "also_copy"))
  use also_copy <- result.try(list.try_map(also_copy, validate_also_copy_path))

  Ok(Config(timeout:, exclude_globs:, also_copy:))
}

fn parse_string_array(
  table: Dict(String, tom.Toml),
  key: String,
) -> Result(List(String), String) {
  case tom.get_array(table, [key]) {
    Ok(entries) ->
      list.try_map(entries, fn(entry) {
        case entry {
          tom.String(value) -> Ok(value)
          _ -> Error(key <> " must be an array of strings")
        }
      })
    Error(tom.NotFound(_)) -> Ok([])
    Error(tom.WrongType(_, expected:, got:)) ->
      Error(key <> " must be " <> expected <> ", got " <> got)
  }
}

fn validate_also_copy_path(path: String) -> Result(String, String) {
  case
    string_contains_parent_segment(path)
    || filepath.is_absolute(path)
    || path == ""
    || path == "."
  {
    True ->
      Error(
        "also_copy paths must be relative to the project root, got \""
        <> path
        <> "\"",
      )
    False -> Ok(path)
  }
}

fn string_contains_parent_segment(path: String) -> Bool {
  path
  |> filepath.split()
  |> list.any(fn(segment) { segment == ".." })
}
