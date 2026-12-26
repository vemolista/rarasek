import filepath
import gleam/list
import gleam/result
import gleam/string
import rarasek/error
import rarasek/glob
import simplifile

pub type SourceFile {
  SourceFile(path: String, content: String)
}

pub fn collect(
  directory: String,
  exclude_globs: List(String),
) -> Result(List(SourceFile), error.RarasekError) {
  use file_paths <- result.try(
    gather_gleam_files(directory)
    |> result.map_error(fn(reason) {
      error.CannotCollectGleamSourceFiles(reason:)
    }),
  )

  let file_paths = filter_excluded_files(file_paths, directory:, exclude_globs:)

  list.try_map(over: file_paths, with: from_path)
  |> result.map_error(fn(reason) { error.CannotReadGleamSourceFiles(reason:) })
}

/// Given a root directory, returns a list of all gleam files in
/// children directories
pub fn gather_gleam_files(
  root_directory: String,
) -> Result(List(String), simplifile.FileError) {
  use files <- result.try(simplifile.get_files(in: root_directory))

  let gleam_files =
    list.filter(files, keeping: fn(file) {
      case filepath.extension(file) {
        Ok(extension) -> extension == "gleam"
        Error(_) -> False
      }
    })

  Ok(gleam_files)
}

/// Removes files whose path matches any of the given glob patterns.
///
/// Patterns are matched both against the path relative to the project root
/// (for example `src/generated/foo.gleam`) and against the path relative to
/// the source directory (for example `generated/foo.gleam`).
pub fn filter_excluded_files(
  files: List(String),
  directory directory: String,
  exclude_globs exclude_globs: List(String),
) -> List(String) {
  case list.is_empty(exclude_globs) {
    True -> files
    False ->
      list.filter(files, fn(path) {
        let relative_path = relative_to_directory(path, directory)
        let root_relative_path = "src/" <> relative_path

        !list.any(exclude_globs, fn(pattern) {
          glob.matches(pattern, root_relative_path)
          || glob.matches(pattern, relative_path)
        })
      })
  }
}

fn from_path(path: String) -> Result(SourceFile, simplifile.FileError) {
  use content <- result.try(simplifile.read(path))
  Ok(SourceFile(path:, content: normalize_newlines(content)))
}

fn normalize_newlines(content: String) -> String {
  string.replace(in: content, each: "\r\n", with: "\n")
}

fn relative_to_directory(path: String, directory: String) -> String {
  let relative_segments =
    drop_path_prefix(filepath.split(path), filepath.split(directory))

  string.join(relative_segments, "/")
}

fn drop_path_prefix(path: List(String), prefix: List(String)) -> List(String) {
  case path, prefix {
    [segment, ..path_rest], [expected, ..prefix_rest] if segment == expected ->
      drop_path_prefix(path_rest, prefix_rest)
    [], [] -> []
    _, [] -> path
    _, _ -> path
  }
}
