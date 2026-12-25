import argv
import filepath
import glance
import gleam/bit_array
import gleam/dict.{type Dict}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/duration
import glint
import rarasek/config
import rarasek/glob
import rarasek/printer
import rarasek/process
import shellout
import simplifile
import snag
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
  CannotRewritePathDependencies(reason: simplifile.FileError)
  CannotWriteRewrittenPathDependencies(
    path: String,
    reason: simplifile.FileError,
  )
  CannotRunBaselineTests(error_code: Int, output: String)
  CannotCollectGleamSourceFiles(reason: simplifile.FileError)
  CannotReadGleamSourceFiles(reason: simplifile.FileError)
  InvalidConfig(path: String, reason: String)
}

fn error_to_string(error: RarasekError) -> String {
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
    CannotRewritePathDependencies(reason:) ->
      "Could not rewrite path dependencies: "
      <> simplifile.describe_error(reason)
    CannotWriteRewrittenPathDependencies(path:, reason:) ->
      "Could not write " <> path <> ": " <> simplifile.describe_error(reason)
    CannotRunBaselineTests(error_code:, output:) ->
      "Baseline tests failed with exit code "
      <> int.to_string(error_code)
      <> ":\n"
      <> output
    CannotCollectGleamSourceFiles(reason:) ->
      "Could not collect the Gleam source files: "
      <> simplifile.describe_error(reason)
    CannotReadGleamSourceFiles(reason:) ->
      "Could not read the Gleam source files: "
      <> simplifile.describe_error(reason)
    InvalidConfig(path:, reason:) ->
      "Invalid configuration in " <> path <> ": " <> reason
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

pub fn main() -> Nil {
  let args = argv.load().arguments

  let cli =
    glint.new()
    |> glint.as_module
    |> glint.with_name("rarasek")
    |> glint.pretty_help(glint.default_pretty_help())
    |> glint.add(at: [], do: command_rarasek())

  glint.run(cli, args)
}

fn timeout_flag() -> glint.Flag(Int) {
  glint.int_flag("timeout")
  |> glint.flag_help(
    "Maximum time in seconds for each mutant's test run (default: 30)",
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
  |> glint.flag_help("List discovered mutants without running tests")
}

fn command_rarasek() -> glint.Command(Nil) {
  use <- glint.command_help("Runs mutation testing")

  use timeout <- glint.flag(timeout_flag())
  use list <- glint.flag(list_flag())

  use _, _, flags <- glint.command()

  let cli_timeout_seconds = case timeout(flags) {
    Ok(seconds) -> Some(seconds)
    Error(_) -> None
  }
  let assert Ok(list_only) = list(flags)

  let printer = printer.new()

  let res = {
    use root <- result.try(
      find_root()
      |> result.map_error(fn(reason) { CannotFindProjectRoot(reason:) }),
    )

    use project <- result.try(load_project(root))

    let timeout = resolve_timeout(cli_timeout_seconds, project.config)
    let timeout_ms = duration.to_milliseconds(timeout)

    case list_only {
      True -> {
        use source_files <- result.try(collect_source_files(
          filepath.join(root, "src"),
          project.config.exclude_globs,
        ))

        let mutants = discover_mutants(source_files)

        list.each(mutants, fn(mutant) {
          printer.println(printer, describe_mutant(mutant))
        })

        Ok(None)
      }

      False -> {
        let copy_path = filepath.join(root, ".rarasek")

        use _ <- result.try(setup_mutation_project(
          root,
          project.config.also_copy,
        ))

        use #(gleam_toml, manifest_toml) <- result.try(
          rewrite_relative_dependencies(project:, target: copy_path),
        )

        use _ <- result.try(write_rewritten_file(
          path: filepath.join(copy_path, "gleam.toml"),
          contents: gleam_toml,
        ))

        use _ <- result.try(write_rewritten_file(
          path: filepath.join(copy_path, "manifest.toml"),
          contents: manifest_toml,
        ))

        // Confirm that the test suite will pass before any mutations
        use _ <- result.try(
          shellout.command(run: "gleam", with: ["test"], in: copy_path, opt: [])
          |> result.map_error(fn(error) {
            let #(error_code, output) = error
            CannotRunBaselineTests(error_code:, output:)
          }),
        )

        use source_files <- result.try(collect_source_files(
          filepath.join(copy_path, "/src"),
          project.config.exclude_globs,
        ))

        printer.println_error(
          printer,
          "source files: " <> list.length(source_files) |> int.to_string,
        )

        let mutants = discover_mutants(source_files)

        printer.println_error(
          printer,
          "mutants identified: " <> list.length(mutants) |> int.to_string,
        )

        let outcomes =
          printer.with_hidden_cursor(fn() {
            mutate(printer, copy_path, mutants, timeout_ms)
          })

        printer.finish_progress(printer)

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
      printer.error(printer, error_to_string(error))
      shellout.exit(1)
    }
  }
}

fn collect_source_files(
  directory: String,
  exclude_globs: List(String),
) -> Result(List(SourceFile), RarasekError) {
  use file_paths <- result.try(
    gather_gleam_files(directory)
    |> result.map_error(fn(reason) { CannotCollectGleamSourceFiles(reason:) }),
  )

  let file_paths = filter_excluded_files(file_paths, directory:, exclude_globs:)

  list.try_map(over: file_paths, with: source_file_from_path)
  |> result.map_error(fn(reason) { CannotReadGleamSourceFiles(reason:) })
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

fn discover_mutants(source_files: List(SourceFile)) -> List(Mutant) {
  list.fold(over: source_files, from: [], with: fn(acc, file) {
    let mutants = find_mutants(in: file)

    list.prepend(acc, mutants)
  })
  |> list.flat_map(with: fn(mutants) {
    // TODO: log that a source file could not be parsed and no mutants were generated
    result.unwrap(mutants, or: [])
  })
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

pub opaque type ParsedToml {
  ParsedToml(source: String, content: Dict(String, tom.Toml))
}

/// Loads and validates the Gleam project rooted at `root`.
///
/// The project must contain `gleam.toml` and `manifest.toml` with valid TOML,
/// as well as the `src` and `test` directories.
pub fn load_project(root: String) -> Result(Project, RarasekError) {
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
      InvalidConfig(path: gleam_toml_path, reason:)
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

fn read_project_file(path: String) -> Result(String, RarasekError) {
  simplifile.read(path)
  |> result.map_error(fn(reason) { CannotReadProjectFile(path:, reason:) })
}

fn parse_toml(
  path path: String,
  content content: String,
) -> Result(ParsedToml, RarasekError) {
  use parsed <- result.try(
    tom.parse(content)
    |> result.map_error(fn(reason) { CannotParseToml(path:, reason:) }),
  )

  Ok(ParsedToml(source: content, content: parsed))
}

fn require_project_directory(path: String) -> Result(Nil, RarasekError) {
  use is_directory <- result.try(
    simplifile.is_directory(path)
    |> result.map_error(fn(reason) {
      CannotCheckProjectDirectory(path:, reason:)
    }),
  )

  case is_directory {
    True -> Ok(Nil)
    False -> Error(CannotFindProjectDirectory(path:))
  }
}

/// Rewrites every local path dependency in `gleam.toml` and `manifest.toml` so
/// that it still points to the same package after the project has been copied
/// into `copy_path`.
///
/// Returns the rewritten `gleam.toml` and `manifest.toml` contents.
pub fn rewrite_relative_dependencies(
  project project: Project,
  target copy_path: String,
) -> Result(#(String, String), RarasekError) {
  use gleam_toml <- result.try(rewrite_path_dependencies(
    content: project.gleam_toml,
    find_path_dependencies: find_gleam_toml_path_dependencies,
    root: project.root,
    target: copy_path,
  ))

  use manifest_toml <- result.try(rewrite_path_dependencies(
    content: project.manifest_toml,
    find_path_dependencies: find_manifest_toml_path_dependencies,
    root: project.root,
    target: copy_path,
  ))

  Ok(#(gleam_toml, manifest_toml))
}

fn rewrite_path_dependencies(
  content content: ParsedToml,
  find_path_dependencies find_path_dependencies: fn(ParsedToml) -> List(String),
  root root: String,
  target copy_path: String,
) -> Result(String, RarasekError) {
  list.try_fold(
    over: find_path_dependencies(content),
    from: content.source,
    with: fn(rewritten, path) {
      let dependency_root = case filepath.is_absolute(path) {
        True -> path
        False -> filepath.join(root, path)
      }

      use new_path <- result.try(get_path(from: copy_path, to: dependency_root))

      Ok(
        rewritten
        |> string.replace("\"" <> path <> "\"", "\"" <> new_path <> "\"")
        |> string.replace("'" <> path <> "'", "'" <> new_path <> "'"),
      )
    },
  )
  |> result.map_error(fn(reason) { CannotRewritePathDependencies(reason:) })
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

fn write_rewritten_file(
  path path: String,
  contents contents: String,
) -> Result(Nil, RarasekError) {
  simplifile.write(to: path, contents:)
  |> result.map_error(fn(reason) {
    CannotWriteRewrittenPathDependencies(path:, reason:)
  })
}

fn get_path(
  from start: String,
  to target: String,
) -> Result(String, simplifile.FileError) {
  use start <- result.try(simplifile.resolve(start))
  use target <- result.try(simplifile.resolve(target))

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
fn find_root() -> Result(String, simplifile.FileError) {
  do_find_root(".")
}

fn do_find_root(path: String) -> Result(String, simplifile.FileError) {
  let manifest = filepath.join(path, "gleam.toml")
  case simplifile.is_file(manifest) {
    Ok(True) -> Ok(path)
    Ok(False) -> do_find_root(filepath.join(path, ".."))
    Error(reason) -> Error(reason)
  }
}

pub fn replace_at(
  source: String,
  at offset: Int,
  length length: Int,
  with replacement: String,
) -> Result(String, Nil) {
  case <<source:utf8>> {
    <<prefix:bytes-size(offset), _:bytes-size(length), rest:bits>> -> {
      bit_array.to_string(<<prefix:bits, replacement:utf8, rest:bits>>)
    }
    _ -> Error(Nil)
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

pub fn setup_mutation_project(
  root_directory: String,
  also_copy: List(String),
) -> Result(Nil, RarasekError) {
  let target_dir = filepath.join(root_directory, ".rarasek")

  // TODO: Probably can be smarter here rather than throwing the whole dir away?
  use _ <- result.try(case simplifile.delete(target_dir) {
    Ok(_) | Error(simplifile.Enoent) -> Ok(Nil)
    Error(err) ->
      Error(CannotSetupMutationProject(
        target_dir,
        reason: err,
        detail: "Cannot delete stale .rarasek folder",
      ))
  })

  use _ <- result.try(
    simplifile.create_directory_all(target_dir)
    |> result.map_error(with: fn(err) {
      CannotSetupMutationProject(
        target_dir,
        reason: err,
        detail: "Cannot create target directory",
      )
    }),
  )

  use _ <- result.try(
    simplifile.copy_directory(
      at: filepath.join(root_directory, "src"),
      to: filepath.join(target_dir, "src"),
    )
    |> result.map_error(with: fn(err) {
      CannotSetupMutationProject(
        target_dir,
        reason: err,
        detail: "Cannot copy source directory",
      )
    }),
  )

  use _ <- result.try(
    simplifile.copy_directory(
      at: filepath.join(root_directory, "test"),
      to: filepath.join(target_dir, "test"),
    )
    |> result.map_error(with: fn(err) {
      CannotSetupMutationProject(
        target_dir,
        reason: err,
        detail: "Cannot copy test directory",
      )
    }),
  )

  use _ <- result.try(
    simplifile.copy_file(
      at: filepath.join(root_directory, "gleam.toml"),
      to: filepath.join(target_dir, "gleam.toml"),
    )
    |> result.map_error(with: fn(err) {
      CannotSetupMutationProject(
        target_dir,
        reason: err,
        detail: "Cannot copy gleam.toml",
      )
    }),
  )

  use _ <- result.try(
    simplifile.copy_file(
      at: filepath.join(root_directory, "manifest.toml"),
      to: filepath.join(target_dir, "manifest.toml"),
    )
    |> result.map_error(with: fn(err) {
      CannotSetupMutationProject(
        target_dir,
        reason: err,
        detail: "Cannot copy manifest.toml",
      )
    }),
  )

  use _ <- result.try(
    list.try_each(also_copy, fn(relative_path) {
      copy_additional_path(root_directory, target_dir, relative_path)
    }),
  )

  Ok(Nil)
}

fn copy_additional_path(
  root_directory: String,
  target_dir: String,
  relative_path: String,
) -> Result(Nil, RarasekError) {
  let source_path = filepath.join(root_directory, relative_path)
  let target_path = filepath.join(target_dir, relative_path)

  let copy_result = {
    use is_directory <- result.try(simplifile.is_directory(source_path))
    case is_directory {
      True -> simplifile.copy_directory(at: source_path, to: target_path)
      False -> {
        use _ <- result.try(
          simplifile.create_directory_all(filepath.directory_name(target_path)),
        )
        simplifile.copy_file(at: source_path, to: target_path)
      }
    }
  }

  copy_result
  |> result.map_error(fn(reason) {
    CannotSetupMutationProject(
      target_dir,
      reason:,
      detail: "Cannot copy additional path " <> relative_path,
    )
  })
}

pub type Mutant {
  Mutant(source_file: SourceFile, span: glance.Span, mutation: Mutation)
}

pub type SourceFile {
  SourceFile(path: String, content: String)
}

pub type Mutation {
  ReplaceBinaryOperator(from: BinaryOperator, to: BinaryOperator)
}

pub type BinaryOperator {
  Add(NumberKind)
  Subtract(NumberKind)
  Multiply(NumberKind)
  Divide(NumberKind)
  LessThan(NumberKind)
  LessThanOrEqual(NumberKind)
  GreaterThan(NumberKind)
  GreaterThanOrEqual(NumberKind)
  And
  Or
  Equal
  NotEqual
}

pub type NumberKind {
  IntKind
  FloatKind
}

pub fn replacement(mutation: Mutation) -> String {
  case mutation {
    ReplaceBinaryOperator(_, to) -> binary_operator_to_string(to)
  }
}

fn binary_operator_to_string(operator: BinaryOperator) -> String {
  case operator {
    Add(IntKind) -> "+"
    Add(FloatKind) -> "+."

    Subtract(IntKind) -> "-"
    Subtract(FloatKind) -> "-."

    Multiply(IntKind) -> "*"
    Multiply(FloatKind) -> "*."

    Divide(IntKind) -> "/"
    Divide(FloatKind) -> "/."

    LessThan(IntKind) -> "<"
    LessThan(FloatKind) -> "<."

    LessThanOrEqual(IntKind) -> "<="
    LessThanOrEqual(FloatKind) -> "<=."

    GreaterThan(IntKind) -> ">"
    GreaterThan(FloatKind) -> ">."

    GreaterThanOrEqual(IntKind) -> ">="
    GreaterThanOrEqual(FloatKind) -> ">=."

    And -> "&&"
    Or -> "||"
    Equal -> "=="
    NotEqual -> "!="
  }
}

pub fn apply(mutant: Mutant, to source: String) {
  replace_at(
    source,
    at: mutant.span.start,
    length: mutant.span.end - mutant.span.start,
    with: replacement(mutant.mutation),
  )
}

pub fn find_mutants(
  in source: SourceFile,
) -> Result(List(Mutant), glance.Error) {
  use parsed <- result.try(glance.module(source.content))

  let ignored_offsets =
    ignored_function_offsets(source.content, parsed.functions)

  let statements =
    parsed.functions
    |> list.filter(fn(function) {
      !list.contains(ignored_offsets, function.definition.location.start)
    })
    |> list.map(fn(function) { function.definition.body })
    |> list.flatten

  Ok(find_mutants_in_statements(source, statements))
}

const ignore_directive = "// rarasek: ignore"

fn ignored_function_offsets(
  source: String,
  functions: List(glance.Definition(glance.Function)),
) -> List(Int) {
  let function_starts =
    functions
    |> list.map(fn(function) {
      let #(line, _) = line_column(source, function.definition.location.start)
      #(line, function.definition.location.start)
    })
    |> list.sort(fn(a, b) { int.compare(a.0, b.0) })

  source
  |> ignore_directive_lines()
  |> list.filter_map(fn(directive_line) {
    function_starts
    |> list.find(fn(function) { function.0 > directive_line })
    |> result.map(fn(function) { function.1 })
  })
  |> list.unique
}

fn ignore_directive_lines(source: String) -> List(Int) {
  source
  |> string.split(on: "\n")
  |> list.index_map(fn(line, index) { #(index + 1, line) })
  |> list.filter(fn(entry) { is_ignore_directive(entry.1) })
  |> list.map(fn(entry) { entry.0 })
}

fn is_ignore_directive(line: String) -> Bool {
  case string.starts_with(line, ignore_directive) {
    False -> False
    True -> {
      let rest =
        string.drop_start(from: line, up_to: string.length(ignore_directive))

      rest == ""
      || string.starts_with(rest, " ")
      || string.starts_with(rest, "\t")
      || string.starts_with(rest, "\r")
    }
  }
}

fn find_mutants_in_statements(
  source_file: SourceFile,
  statements: List(glance.Statement),
) -> List(Mutant) {
  list.flat_map(statements, with: fn(statement) {
    find_mutants_in_statement(source_file, statement)
  })
}

fn find_mutants_in_statement(
  source_file: SourceFile,
  statement: glance.Statement,
) -> List(Mutant) {
  case statement {
    glance.Use(_, _, func) -> find_mutants_in_expression(source_file, func)
    glance.Assignment(_, _, _, _, expression) ->
      find_mutants_in_expression(source_file, expression)
    glance.Assert(_, _, _) -> []
    glance.Expression(expression) -> {
      find_mutants_in_expression(source_file, expression)
    }
  }
}

fn find_mutants_in_expression(
  source_file: SourceFile,
  expression: glance.Expression,
) -> List(Mutant) {
  case expression {
    glance.NegateInt(value:, ..) | glance.NegateBool(value:, ..) ->
      find_mutants_in_expression(source_file, value)

    glance.Block(statements:, ..) ->
      find_mutants_in_statements(source_file, statements)

    glance.BinaryOperator(name:, left:, right:, ..) ->
      find_mutants_in_binary_operator(source_file, name, left, right)

    glance.Echo(expression:, message:, ..) ->
      list.append(
        find_mutants_in_optional_expression(source_file, expression),
        find_mutants_in_optional_expression(source_file, message),
      )

    glance.Tuple(elements:, ..) ->
      find_mutants_in_expressions(source_file, elements)

    glance.List(elements:, rest:, ..) ->
      list.append(
        find_mutants_in_expressions(source_file, elements),
        find_mutants_in_optional_expression(source_file, rest),
      )

    glance.Fn(body:, ..) -> find_mutants_in_statements(source_file, body)

    glance.RecordUpdate(record:, fields:, ..) ->
      list.append(
        find_mutants_in_expression(source_file, record),
        find_mutants_in_record_update_fields(source_file, fields),
      )

    glance.FieldAccess(container:, ..) ->
      find_mutants_in_expression(source_file, container)

    glance.Call(function:, arguments:, ..) ->
      find_mutants_in_application(source_file, function, arguments)

    glance.FnCapture(function:, arguments_before:, arguments_after:, ..) ->
      find_mutants_in_application(
        source_file,
        function,
        list.append(arguments_before, arguments_after),
      )

    glance.TupleIndex(tuple:, ..) ->
      find_mutants_in_expression(source_file, tuple)

    glance.BitString(segments:, ..) ->
      find_mutants_in_bit_string_segments(source_file, segments)

    glance.Case(subjects:, clauses:, ..) ->
      list.append(
        find_mutants_in_expressions(source_file, subjects),
        find_mutants_in_clauses(source_file, clauses),
      )

    glance.Panic(message:, ..) | glance.Todo(message:, ..) ->
      find_mutants_in_optional_expression(source_file, message)

    glance.Int(..)
    | glance.Float(..)
    | glance.String(..)
    | glance.Variable(..) -> []
  }
}

fn find_mutants_in_expressions(
  source_file: SourceFile,
  expressions: List(glance.Expression),
) -> List(Mutant) {
  list.flat_map(expressions, with: fn(expression) {
    find_mutants_in_expression(source_file, expression)
  })
}

fn find_mutants_in_optional_expression(
  source_file: SourceFile,
  expression: Option(glance.Expression),
) -> List(Mutant) {
  case expression {
    Some(expression) -> find_mutants_in_expression(source_file, expression)
    None -> []
  }
}

fn find_mutants_in_fields(
  source_file: SourceFile,
  fields: List(glance.Field(glance.Expression)),
) -> List(Mutant) {
  list.flat_map(fields, with: fn(field) {
    case field {
      glance.LabelledField(item:, ..) ->
        find_mutants_in_expression(source_file, item)
      glance.ShorthandField(..) -> []
      glance.UnlabelledField(item:) ->
        find_mutants_in_expression(source_file, item)
    }
  })
}

fn find_mutants_in_application(
  source_file: SourceFile,
  function: glance.Expression,
  arguments: List(glance.Field(glance.Expression)),
) -> List(Mutant) {
  list.append(
    find_mutants_in_expression(source_file, function),
    find_mutants_in_fields(source_file, arguments),
  )
}

fn find_mutants_in_record_update_fields(
  source_file: SourceFile,
  fields: List(glance.RecordUpdateField(glance.Expression)),
) -> List(Mutant) {
  list.flat_map(fields, with: fn(field) {
    case field {
      glance.RecordUpdateField(item:, ..) ->
        find_mutants_in_optional_expression(source_file, item)
    }
  })
}

fn find_mutants_in_clauses(
  source_file: SourceFile,
  clauses: List(glance.Clause),
) -> List(Mutant) {
  list.flat_map(clauses, with: fn(clause) {
    case clause {
      glance.Clause(guard:, body:, ..) ->
        list.append(
          find_mutants_in_optional_expression(source_file, guard),
          find_mutants_in_expression(source_file, body),
        )
    }
  })
}

fn find_mutants_in_bit_string_segments(
  source_file: SourceFile,
  segments: List(
    #(glance.Expression, List(glance.BitStringSegmentOption(glance.Expression))),
  ),
) -> List(Mutant) {
  list.flat_map(segments, with: fn(segment) {
    let #(expression, options) = segment

    list.append(
      find_mutants_in_expression(source_file, expression),
      find_mutants_in_bit_string_options(source_file, options),
    )
  })
}

fn find_mutants_in_bit_string_options(
  source_file: SourceFile,
  options: List(glance.BitStringSegmentOption(glance.Expression)),
) -> List(Mutant) {
  list.flat_map(options, with: fn(option) {
    case option {
      glance.SizeValueOption(expression) ->
        find_mutants_in_expression(source_file, expression)
      _ -> []
    }
  })
}

fn find_mutants_in_binary_operator(
  source_file: SourceFile,
  name: glance.BinaryOperator,
  left: glance.Expression,
  right: glance.Expression,
) -> List(Mutant) {
  let operand_mutants =
    list.append(
      find_mutants_in_expression(source_file, left),
      find_mutants_in_expression(source_file, right),
    )

  case binary_operator_from_glance(name) {
    Error(_) -> operand_mutants
    Ok(operator) -> {
      case
        binary_operator_span(
          source_file.content,
          left.location,
          right.location,
          binary_operator_to_string(operator),
        )
      {
        Error(_) -> operand_mutants
        Ok(span) -> {
          let operator_mutants =
            binary_replacements(operator)
            |> list.map(fn(replacement) {
              Mutant(
                source_file:,
                span:,
                mutation: ReplaceBinaryOperator(from: operator, to: replacement),
              )
            })

          list.append(operator_mutants, operand_mutants)
        }
      }
    }
  }
}

fn binary_operator_span(
  source: String,
  left: glance.Span,
  right: glance.Span,
  operator: String,
) -> Result(glance.Span, Nil) {
  let start = left.end
  let length = right.start - start
  let between = case <<source:utf8>> {
    <<_:bytes-size(start), between:bytes-size(length), _:bits>> ->
      bit_array.to_string(between)
    _ -> Error(Nil)
  }

  use between <- result.try(between)
  let stripped = strip_whitespace_and_comments(between)

  case string.starts_with(stripped, operator) {
    True -> {
      let operator_start =
        left.end
        + { bit_array.from_string(between) |> bit_array.byte_size }
        - { bit_array.from_string(stripped) |> bit_array.byte_size }
      Ok(glance.Span(
        operator_start,
        operator_start
          + { bit_array.from_string(operator) |> bit_array.byte_size },
      ))
    }
    False -> Error(Nil)
  }
}

fn strip_whitespace_and_comments(source: String) -> String {
  let stripped = string.trim_start(source)

  case string.starts_with(stripped, "//") {
    True ->
      case string.split_once(stripped, on: "\n") {
        Ok(#(_, rest)) -> strip_whitespace_and_comments(rest)
        Error(_) -> ""
      }
    False -> stripped
  }
}

fn binary_replacements(operator: BinaryOperator) -> List(BinaryOperator) {
  case operator {
    Add(kind) -> [Subtract(kind), Multiply(kind), Divide(kind)]
    Subtract(kind) -> [Add(kind), Multiply(kind), Divide(kind)]
    Multiply(kind) -> [Add(kind), Divide(kind), Subtract(kind)]
    Divide(kind) -> [Add(kind), Subtract(kind), Multiply(kind)]
    LessThan(kind) -> [
      LessThanOrEqual(kind),
      GreaterThan(kind),
      GreaterThanOrEqual(kind),
    ]
    LessThanOrEqual(kind) -> [
      LessThan(kind),
      GreaterThan(kind),
      GreaterThanOrEqual(kind),
    ]
    GreaterThan(kind) -> [
      LessThan(kind),
      LessThanOrEqual(kind),
      GreaterThanOrEqual(kind),
    ]
    GreaterThanOrEqual(kind) -> [
      LessThan(kind),
      LessThanOrEqual(kind),
      GreaterThan(kind),
    ]
    And -> [Or]
    Or -> [And]
    Equal -> [NotEqual]
    NotEqual -> [Equal]
  }
}

fn binary_operator_from_glance(
  operator: glance.BinaryOperator,
) -> Result(BinaryOperator, Nil) {
  case operator {
    glance.AddInt -> Ok(Add(IntKind))
    glance.AddFloat -> Ok(Add(FloatKind))

    glance.SubInt -> Ok(Subtract(IntKind))
    glance.SubFloat -> Ok(Subtract(FloatKind))

    glance.MultInt -> Ok(Multiply(IntKind))
    glance.MultFloat -> Ok(Multiply(FloatKind))

    glance.DivInt -> Ok(Divide(IntKind))
    glance.DivFloat -> Ok(Divide(FloatKind))

    glance.LtInt -> Ok(LessThan(IntKind))
    glance.LtFloat -> Ok(LessThan(FloatKind))

    glance.LtEqInt -> Ok(LessThanOrEqual(IntKind))
    glance.LtEqFloat -> Ok(LessThanOrEqual(FloatKind))

    glance.GtInt -> Ok(GreaterThan(IntKind))
    glance.GtFloat -> Ok(GreaterThan(FloatKind))

    glance.GtEqInt -> Ok(GreaterThanOrEqual(IntKind))
    glance.GtEqFloat -> Ok(GreaterThanOrEqual(FloatKind))

    glance.And -> Ok(And)
    glance.Or -> Ok(Or)
    glance.Eq -> Ok(Equal)
    glance.NotEq -> Ok(NotEqual)

    glance.RemainderInt | glance.Pipe | glance.Concatenate -> Error(Nil)
  }
}

type MutationFoldState {
  MutationFoldState(
    mutation_outcomes: List(MutationOutcome),
    mutants_caught: Int,
    mutants_missed: Int,
    mutants_unviable: Int,
    mutants_timeout: Int,
  )
}

pub fn mutate(
  printer: printer.Printer,
  project_root: String,
  mutants: List(Mutant),
  timeout_ms: Int,
) -> List(MutationOutcome) {
  let fold_result =
    list.fold(
      over: mutants,
      from: MutationFoldState(
        mutation_outcomes: [],
        mutants_caught: 0,
        mutants_missed: 0,
        mutants_unviable: 0,
        mutants_timeout: 0,
      ),
      with: fn(acc: MutationFoldState, mutant) {
        let outcome = mutate_one(project_root, mutant, timeout_ms)

        let mutation_outcomes = list.prepend(acc.mutation_outcomes, outcome)
        let new_acc = case outcome {
          Caught(_) ->
            MutationFoldState(
              ..acc,
              mutation_outcomes:,
              mutants_caught: acc.mutants_caught + 1,
            )
          Missed(_) ->
            MutationFoldState(
              ..acc,
              mutation_outcomes:,
              mutants_missed: acc.mutants_missed + 1,
            )
          Unviable(_) ->
            MutationFoldState(
              ..acc,
              mutation_outcomes:,
              mutants_unviable: acc.mutants_unviable + 1,
            )
          Timeout(_) ->
            MutationFoldState(
              ..acc,
              mutation_outcomes:,
              mutants_timeout: acc.mutants_timeout + 1,
            )
        }

        printer.progress(
          printer,
          "caught: "
            <> int.to_string(new_acc.mutants_caught)
            <> " "
            <> "missed: "
            <> int.to_string(new_acc.mutants_missed)
            <> " "
            <> "unviable: "
            <> int.to_string(new_acc.mutants_unviable)
            <> " "
            <> "timeout: "
            <> int.to_string(new_acc.mutants_timeout),
        )

        new_acc
      },
    )

  fold_result.mutation_outcomes
}

pub type MutationOutcome {
  // Test failed with this mutant applied.
  Caught(mutant: Mutant)
  // No test failed with this mutant applied.
  Missed(mutant: Mutant)
  // Mutation caused the test suite to run for a long time.
  Timeout(mutant: Mutant)
  // The attempted mutation does not compile.
  Unviable(mutant: Mutant)
}

/// The default time limit for each mutant's test run, in milliseconds.
pub const default_mutation_timeout_ms = 30_000

pub fn mutate_one(
  project_root: String,
  mutant: Mutant,
  timeout_ms: Int,
) -> MutationOutcome {
  let assert Ok(mutated) =
    replace_at(
      mutant.source_file.content,
      at: mutant.span.start,
      length: mutant.span.end - mutant.span.start,
      with: replacement(mutant.mutation),
    )

  let assert Ok(_) =
    simplifile.write(to: mutant.source_file.path, contents: mutated)

  let outcome = case
    shellout.command("gleam", with: ["check"], in: project_root, opt: [])
  {
    Error(_) -> Unviable(mutant)
    Ok(_) -> {
      case
        process.run_with_timeout(
          executable: "gleam",
          arguments: ["test"],
          directory: project_root,
          timeout_ms: timeout_ms,
        )
      {
        process.Completed(_) -> Missed(mutant)
        process.Failed(_, _) -> Caught(mutant)
        process.TimedOut(_) -> Timeout(mutant)
      }
    }
  }

  let assert Ok(_) =
    simplifile.write(
      to: mutant.source_file.path,
      contents: mutant.source_file.content,
    )

  outcome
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
        |> list.map(with: fn(outcome) { describe_mutant(outcome.mutant) })
        |> string.join(with: "\n")
    }
  }
}

fn describe_mutant(mutant: Mutant) -> String {
  let #(line, column) =
    line_column(mutant.source_file.content, mutant.span.start)

  relative_to_src(mutant.source_file.path)
  <> ":"
  <> int.to_string(line)
  <> ":"
  <> int.to_string(column)
  <> " "
  <> mutation_to_string(mutant.mutation)
}

fn relative_to_src(path: String) -> String {
  let parts = string.split(path, on: "/src/")
  case parts {
    [_, ..] -> "src/" <> result.unwrap(list.last(parts), or: "")
    _ -> path
  }
}

fn mutation_to_string(mutation: Mutation) -> String {
  case mutation {
    ReplaceBinaryOperator(from:, to:) ->
      "replace "
      <> binary_operator_to_string(from)
      <> " with "
      <> binary_operator_to_string(to)
  }
}

pub fn line_column(source: String, offset: Int) -> #(Int, Int) {
  // Lines are split on "\n"; each split line loses its newline byte.
  find_line(string.split(source, on: "\n"), offset, 0, 1)
}

fn find_line(
  lines: List(String),
  offset: Int,
  line_start: Int,
  line: Int,
) -> #(Int, Int) {
  case lines {
    [] -> #(line, 1)
    [text, ..rest] -> {
      let line_end =
        line_start + { bit_array.from_string(text) |> bit_array.byte_size }
      case offset <= line_end {
        True -> #(line, column_in_line(text, offset - line_start) + 1)
        False -> find_line(rest, offset, line_end + 1, line + 1)
      }
    }
  }
}

fn column_in_line(line: String, byte_offset: Int) -> Int {
  let #(_, column) =
    line
    |> string.to_graphemes
    |> list.fold(#(0, 0), fn(acc, grapheme) {
      let #(bytes, column) = acc
      case bytes < byte_offset {
        True -> #(
          bytes + { bit_array.from_string(grapheme) |> bit_array.byte_size },
          column + 1,
        )
        False -> acc
      }
    })

  column
}
