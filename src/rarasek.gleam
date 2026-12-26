import argv
import filepath
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/duration
import glint
import rarasek/config
import rarasek/error
import rarasek/glob
import rarasek/mutant.{
  type Mutant, type MutationOutcome, type SourceFile, Caught, Missed, SourceFile,
  Timeout, Unviable,
}
import rarasek/printer
import rarasek/process
import rarasek/project
import rarasek/version
import shellout
import simplifile
import snag

pub fn main() -> Nil {
  let args = argv.load().arguments

  let cli =
    glint.new()
    |> glint.as_module
    |> glint.with_name("rarasek")
    |> with_pretty_help
    |> glint.add(at: [], do: command_rarasek())

  glint.run(cli, args)
}

fn with_pretty_help(cli: glint.Glint(a)) -> glint.Glint(a) {
  case printer.stdout_is_terminal() {
    True -> glint.pretty_help(cli, glint.default_pretty_help())
    False -> cli
  }
}

fn timeout_flag() -> glint.Flag(Int) {
  glint.int_flag("timeout")
  |> glint.flag_help(
    "Maximum time in seconds for each baseline test, check, and mutant test run (default: 30)",
  )
  |> glint.flag_constraint(fn(seconds) {
    case seconds > 0 {
      True -> Ok(seconds)
      False ->
        snag.error(
          "timeout must be a positive number of seconds, got "
          <> int.to_string(seconds),
        )
    }
  })
}

fn list_flag() -> glint.Flag(Bool) {
  glint.bool_flag("list")
  |> glint.flag_default(False)
  |> glint.flag_help("Run only the discovery phase")
}

fn version_flag() -> glint.Flag(Bool) {
  glint.bool_flag("version")
  |> glint.flag_default(False)
  |> glint.flag_help("Print the version")
}

fn command_rarasek() -> glint.Command(Nil) {
  use <- glint.command_help("Runs mutation testing")

  use timeout <- glint.flag(timeout_flag())
  use list <- glint.flag(list_flag())
  use show_version <- glint.flag(version_flag())

  use _, _, flags <- glint.command()

  let assert Ok(list_only) = list(flags)
  let assert Ok(show_version) = show_version(flags)

  let printer = printer.new()

  case show_version {
    True -> printer.println(printer, "rarasek " <> version.version)
    False -> {
      let cli_timeout_seconds = case timeout(flags) {
        Ok(seconds) -> Some(seconds)
        Error(_) -> None
      }

      run_mutation_testing(printer, cli_timeout_seconds, list_only)
    }
  }
}

fn run_mutation_testing(
  printer: printer.Printer,
  cli_timeout_seconds: Option(Int),
  list_only: Bool,
) -> Nil {
  let res = {
    use root <- result.try(project.find_root())
    use loaded <- result.try(project.load(root))

    let timeout = resolve_timeout(cli_timeout_seconds, loaded.config)
    let timeout_ms = duration.to_milliseconds(timeout)

    case list_only {
      True -> {
        use source_files <- result.try(collect_source_files(
          filepath.join(loaded.root, "src"),
          loaded.config.exclude_globs,
        ))

        use mutants <- result.try(discover_mutants(source_files))

        list.each(mutants, fn(m) {
          printer.println(printer, mutant.describe(m))
        })

        Ok(None)
      }

      False -> {
        use copy_path <- result.try(project.setup_for_mutation(loaded))

        // Confirm that the test suite will pass before any mutations
        use _ <- result.try(run_baseline_tests(copy_path, timeout_ms))

        use source_files <- result.try(collect_source_files(
          filepath.join(copy_path, "src"),
          loaded.config.exclude_globs,
        ))

        printer.println_error(
          printer,
          "source files: " <> list.length(source_files) |> int.to_string,
        )

        use mutants <- result.try(discover_mutants(source_files))

        printer.println_error(
          printer,
          "mutants identified: " <> list.length(mutants) |> int.to_string,
        )

        use outcomes <- result.try(mutate(
          printer,
          copy_path,
          mutants,
          timeout_ms,
        ))
        Ok(Some(outcomes))
      }
    }
  }

  case res {
    Ok(None) -> Nil

    Ok(Some(outcomes)) -> {
      printer.println(printer, report(outcomes))

      case exit_code_for_outcomes(outcomes) {
        0 -> Nil
        code -> shellout.exit(code)
      }
    }

    Error(error) -> {
      printer.error(printer, error.describe(error))
      shellout.exit(1)
    }
  }
}

fn run_baseline_tests(
  project_root: String,
  timeout_ms: Int,
) -> Result(Nil, error.RarasekError) {
  case
    process.run_with_timeout(
      executable: "gleam",
      arguments: ["test"],
      directory: project_root,
      timeout_ms: timeout_ms,
    )
  {
    process.Completed(_) -> Ok(Nil)
    process.Failed(code: error_code, output:) ->
      Error(error.CannotRunBaselineTests(error_code:, output:))
    process.TimedOut(output) -> Error(error.BaselineTestsTimedOut(output:))
  }
}

fn collect_source_files(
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

  list.try_map(over: file_paths, with: source_file_from_path)
  |> result.map_error(fn(reason) { error.CannotReadGleamSourceFiles(reason:) })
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

fn discover_mutants(
  source_files: List(SourceFile),
) -> Result(List(Mutant), error.RarasekError) {
  let results =
    list.map(source_files, fn(file) {
      #(file.path, mutant.find_mutants(in: file))
    })

  let errors =
    results
    |> list.filter_map(fn(result) {
      let #(path, parsed) = result
      case parsed {
        Error(reason) -> Ok(error.SourceParseError(path:, reason:))
        Ok(_) -> Error(Nil)
      }
    })

  case errors {
    [] ->
      Ok(
        list.flat_map(results, fn(result) {
          let #(_, parsed) = result
          result.unwrap(parsed, [])
        }),
      )
    _ -> Error(error.CannotParseGleamSourceFiles(errors:))
  }
}

fn source_file_from_path(
  path: String,
) -> Result(SourceFile, simplifile.FileError) {
  use content <- result.try(simplifile.read(path))
  Ok(SourceFile(path:, content: normalize_newlines(content)))
}

fn normalize_newlines(content: String) -> String {
  string.replace(in: content, each: "\r\n", with: "\n")
}

/// Resolves the timeout for each mutant's test run.
///
/// The CLI value takes precedence over the project configuration.
pub fn resolve_timeout(
  cli_timeout_seconds: Option(Int),
  project_config: config.Config,
) -> duration.Duration {
  case cli_timeout_seconds {
    Some(seconds) -> duration.seconds(seconds)
    None -> project_config.timeout
  }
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

pub fn mutate(
  printer: printer.Printer,
  project_root: String,
  mutants: List(Mutant),
  timeout_ms: Int,
) -> Result(List(MutationOutcome), error.RarasekError) {
  list.try_fold(over: mutants, from: [], with: fn(outcomes, m) {
    use outcome <- result.try(mutant.mutate_one(project_root, m, timeout_ms))
    printer.println_error(printer, outcome_line(outcome))
    Ok(list.prepend(outcomes, outcome))
  })
}

fn outcome_line(outcome: MutationOutcome) -> String {
  case outcome {
    Caught(mutant: m) -> "caught " <> mutant.describe(m)
    Missed(mutant: m) -> "missed " <> mutant.describe(m)
    Unviable(mutant: m) -> "unviable " <> mutant.describe(m)
    Timeout(mutant: m) -> "timeout " <> mutant.describe(m)
  }
}

/// Returns the process exit code for a mutation run.
///
/// `2` when any mutant was missed or timed out, `0` otherwise.
pub fn exit_code_for_outcomes(outcomes: List(MutationOutcome)) -> Int {
  case
    list.any(outcomes, fn(outcome) {
      case outcome {
        Missed(_) | Timeout(_) -> True
        Caught(_) | Unviable(_) -> False
      }
    })
  {
    True -> 2
    False -> 0
  }
}

pub fn report(outcomes: List(MutationOutcome)) -> String {
  "Mutation results:\n"
  <> "    caught: "
  <> list.count(outcomes, fn(outcome) { outcome == Caught(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> "    missed: "
  <> list.count(outcomes, fn(outcome) { outcome == Missed(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> "    unviable: "
  <> list.count(outcomes, fn(outcome) { outcome == Unviable(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> "    timed out: "
  <> list.count(outcomes, fn(outcome) { outcome == Timeout(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> {
    case
      list.count(outcomes, fn(outcome) { outcome == Missed(outcome.mutant) })
    {
      0 -> ""
      _ ->
        "Missed mutants:\n"
        <> list.filter(outcomes, fn(outcome) {
          outcome == Missed(outcome.mutant)
        })
        |> list.map(with: fn(outcome) { mutant.describe(outcome.mutant) })
        |> string.join(with: "\n")
    }
  }
}
