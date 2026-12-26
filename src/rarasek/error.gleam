import glance
import gleam/int
import gleam/list
import gleam/string
import rarasek/path.{relative_to_src}
import simplifile
import tom

pub type RarasekError {
  CannotFindProjectRoot(reason: simplifile.FileError)
  CannotReadProjectFile(path: String, reason: simplifile.FileError)
  CannotParseToml(path: String, reason: tom.ParseError)
  CannotFindProjectDirectory(path: String)
  CannotCheckProjectDirectory(path: String, reason: simplifile.FileError)
  CannotSetupMutationProject(
    target_directory: String,
    reason: simplifile.FileError,
    detail: String,
  )
  CannotRewritePathDependencies(path: String)
  CannotWriteRewrittenPathDependencies(
    path: String,
    reason: simplifile.FileError,
  )
  CannotRunBaselineTests(error_code: Int, output: String)
  BaselineTestsTimedOut(output: String)
  CannotCollectGleamSourceFiles(reason: simplifile.FileError)
  CannotReadGleamSourceFiles(reason: simplifile.FileError)
  CannotParseGleamSourceFiles(errors: List(SourceParseError))
  CannotFindSelectedSourceFiles(patterns: List(String))
  CannotApplyMutation(path: String, line: Int, column: Int, mutation: String)
  CannotWriteMutatedSource(path: String, reason: simplifile.FileError)
  CannotRestoreSourceFile(path: String, reason: simplifile.FileError)
  InvalidConfig(path: String, reason: String)
}

pub type SourceParseError {
  SourceParseError(path: String, reason: glance.Error)
}

pub fn describe(error: RarasekError) -> String {
  case error {
    CannotFindProjectRoot(reason:) ->
      "Could not find the project root: " <> simplifile.describe_error(reason)
    CannotReadProjectFile(path:, reason:) ->
      "Could not read " <> path <> ": " <> simplifile.describe_error(reason)
    CannotParseToml(path:, reason:) ->
      "Could not parse " <> path <> ": " <> parse_error_to_string(reason)
    CannotFindProjectDirectory(path:) ->
      "Could not find the project directory " <> path
    CannotCheckProjectDirectory(path:, reason:) ->
      "Could not check the project directory "
      <> path
      <> ": "
      <> simplifile.describe_error(reason)
    CannotSetupMutationProject(target_directory:, reason:, detail:) ->
      "Could not set up the mutation project in "
      <> target_directory
      <> ": "
      <> simplifile.describe_error(reason)
      <> " ("
      <> detail
      <> ")"
    CannotRewritePathDependencies(path:) ->
      "Could not rewrite path dependency " <> path
    CannotWriteRewrittenPathDependencies(path:, reason:) ->
      "Could not write " <> path <> ": " <> simplifile.describe_error(reason)
    CannotRunBaselineTests(error_code:, output:) ->
      "Baseline tests failed with exit code "
      <> int.to_string(error_code)
      <> ":\n"
      <> output
    BaselineTestsTimedOut(output:) -> "Baseline tests timed out:\n" <> output
    CannotCollectGleamSourceFiles(reason:) ->
      "Could not collect the Gleam source files: "
      <> simplifile.describe_error(reason)
    CannotReadGleamSourceFiles(reason:) ->
      "Could not read the Gleam source files: "
      <> simplifile.describe_error(reason)
    CannotParseGleamSourceFiles(errors:) -> {
      let details =
        errors
        |> list.map(fn(error) {
          "  "
          <> relative_to_src(error.path)
          <> ": "
          <> glance_error_to_string(error.reason)
        })
        |> string.join(with: "\n")

      "Could not parse the following Gleam source files:\n" <> details
    }
    CannotFindSelectedSourceFiles(patterns:) -> {
      let details =
        patterns
        |> list.map(fn(pattern) { "  " <> pattern })
        |> string.join(with: "\n")

      "Could not find source files matching:\n" <> details
    }
    CannotApplyMutation(path:, line:, column:, mutation:) ->
      "Could not apply the mutation "
      <> mutation
      <> " at "
      <> relative_to_src(path)
      <> ":"
      <> int.to_string(line)
      <> ":"
      <> int.to_string(column)
    CannotWriteMutatedSource(path:, reason:) ->
      "Could not write the mutated source "
      <> path
      <> ": "
      <> simplifile.describe_error(reason)
    CannotRestoreSourceFile(path:, reason:) ->
      "Could not restore the original source "
      <> path
      <> ": "
      <> simplifile.describe_error(reason)
    InvalidConfig(path:, reason:) ->
      "Invalid configuration in " <> path <> ": " <> reason
  }
}

fn glance_error_to_string(error: glance.Error) -> String {
  case error {
    glance.UnexpectedEndOfInput -> "unexpected end of input"
    glance.UnexpectedToken(token:, position:) ->
      "unexpected token "
      <> string.inspect(token)
      <> " at byte offset "
      <> int.to_string(position.byte_offset)
  }
}

fn parse_error_to_string(error: tom.ParseError) -> String {
  case error {
    tom.Unexpected(got:, expected:) ->
      "unexpected " <> got <> ", expected " <> expected
    tom.KeyAlreadyInUse(key:) ->
      "key " <> string.join(key, ".") <> " is already in use"
  }
}
