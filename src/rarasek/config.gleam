import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/result
import gleam/time/duration
import tom

pub type Config {
  Config(timeout: duration.Duration, exclude_globs: List(String))
}

pub fn default_timeout() -> duration.Duration {
  duration.seconds(30)
}

pub fn default() -> Config {
  Config(timeout: default_timeout(), exclude_globs: [])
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

  use exclude_globs <- result.try(case tom.get_array(table, ["exclude_globs"]) {
    Ok(entries) ->
      list.try_map(entries, fn(entry) {
        case entry {
          tom.String(pattern) -> Ok(pattern)
          _ -> Error("exclude_globs must be an array of strings")
        }
      })
    Error(tom.NotFound(_)) -> Ok([])
    Error(tom.WrongType(_, expected:, got:)) ->
      Error("exclude_globs must be " <> expected <> ", got " <> got)
  })

  Ok(Config(timeout:, exclude_globs:))
}
