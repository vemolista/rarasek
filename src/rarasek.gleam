import argv
import filepath
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/time/duration
import glint
import rarasek/config
import rarasek/error
import rarasek/mutant.{type Mutant}
import rarasek/mutant_runner.{type MutationOutcome}
import rarasek/printer
import rarasek/process
import rarasek/project
import rarasek/report
import rarasek/source_file.{type SourceFile}
import rarasek/version
import shellout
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

fn file_flag() -> glint.Flag(List(String)) {
  glint.strings_flag("file")
  |> glint.flag_default([])
  |> glint.flag_help(
    "Only run mutant discovery for files matching these comma-separated glob patterns",
  )
}

fn command_rarasek() -> glint.Command(Nil) {
  use <- glint.command_help("Runs mutation testing")

  use timeout <- glint.flag(timeout_flag())
  use list <- glint.flag(list_flag())
  use show_version <- glint.flag(version_flag())
  use files <- glint.flag(file_flag())

  use _, _, flags <- glint.command()

  let assert Ok(list_only) = list(flags)
  let assert Ok(show_version) = show_version(flags)
  let assert Ok(selected_files) = files(flags)

  let printer = printer.new()

  case show_version {
    True -> printer.println(printer, "rarasek " <> version.version)
    False -> {
      let cli_timeout_seconds = case timeout(flags) {
        Ok(seconds) -> Some(seconds)
        Error(_) -> None
      }

      run_mutation_testing(
        printer,
        cli_timeout_seconds,
        list_only,
        selected_files,
      )
    }
  }
}

fn run_mutation_testing(
  printer: printer.Printer,
  cli_timeout_seconds: Option(Int),
  list_only: Bool,
  selected_files: List(String),
) -> Nil {
  let res = {
    use root <- result.try(project.find_root())
    use loaded <- result.try(project.load(root))

    let timeout = resolve_timeout(cli_timeout_seconds, loaded.config)
    let timeout_ms = duration.to_milliseconds(timeout)

    case list_only {
      True -> {
        use source_files <- result.try(collect_source_files(
          source_directory: filepath.join(loaded.root, "src"),
          exclude_globs: loaded.config.exclude_globs,
          selected_files:,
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
          source_directory: filepath.join(copy_path, "src"),
          exclude_globs: loaded.config.exclude_globs,
          selected_files:,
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
      printer.println(printer, report.report(outcomes))

      case report.exit_code_for_outcomes(outcomes) {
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

fn collect_source_files(
  source_directory source_directory: String,
  exclude_globs exclude_globs: List(String),
  selected_files selected_files: List(String),
) -> Result(List(SourceFile), error.RarasekError) {
  use files <- result.try(source_file.collect(source_directory, exclude_globs))

  source_file.select_files(
    files,
    directory: source_directory,
    selected_patterns: selected_files,
  )
  |> result.map_error(fn(patterns) {
    error.CannotFindSelectedSourceFiles(patterns:)
  })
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

pub fn resolve_timeout(
  cli_timeout_seconds: Option(Int),
  project_config: config.Config,
) -> duration.Duration {
  case cli_timeout_seconds {
    Some(seconds) -> duration.seconds(seconds)
    None -> project_config.timeout
  }
}

fn mutate(
  printer: printer.Printer,
  project_root: String,
  mutants: List(Mutant),
  timeout_ms: Int,
) -> Result(List(MutationOutcome), error.RarasekError) {
  list.try_fold(over: mutants, from: [], with: fn(outcomes, m) {
    use outcome <- result.try(mutant_runner.mutate_one(
      project_root,
      m,
      timeout_ms,
    ))
    printer.println_error(printer, report.outcome_line(outcome))
    Ok(list.prepend(outcomes, outcome))
  })
}
