import filepath
import fixtures
import glance
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleam/time/duration
import gleeunit
import rarasek
import rarasek/config
import rarasek/error as rarasek_error
import simplifile
import temporary

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn gather_gleam_files_test() {
  use dir <- temporary.create(temporary.directory())
  use _ <- temporary.create(
    temporary.file()
    |> temporary.in_directory(dir)
    |> temporary.with_prefix("file1")
    |> temporary.with_suffix(".gleam"),
  )

  use _ <- temporary.create(
    temporary.file()
    |> temporary.in_directory(dir)
    |> temporary.with_prefix("file2")
    |> temporary.with_suffix(".notgleam"),
  )

  use nested_dir <- temporary.create(
    temporary.directory() |> temporary.in_directory(dir),
  )

  use _ <- temporary.create(
    temporary.file()
    |> temporary.in_directory(nested_dir)
    |> temporary.with_prefix("file3")
    |> temporary.with_suffix(".gleam"),
  )

  let assert Ok(result) = rarasek.gather_gleam_files(dir)
  assert result
    |> list.map(filepath.base_name)
    |> list.filter(fn(file) {
      string.starts_with(file, "file1") || string.starts_with(file, "file3")
    })
    |> list.length
    == 2
}

pub fn filter_excluded_files_test() {
  let files = [
    "./src/main.gleam",
    "./src/generated/a.gleam",
    "./src/generated/deep/b.gleam",
    "./src/keep.gleam",
    "./src/keep_ffi.gleam",
  ]

  assert rarasek.filter_excluded_files(
      files,
      directory: "./src",
      exclude_globs: ["src/generated/**", "**/*_ffi.gleam"],
    )
    == ["./src/main.gleam", "./src/keep.gleam"]

  assert rarasek.filter_excluded_files(
      files,
      directory: "./src",
      exclude_globs: ["generated/*.gleam"],
    )
    == [
      "./src/main.gleam",
      "./src/generated/deep/b.gleam",
      "./src/keep.gleam",
      "./src/keep_ffi.gleam",
    ]

  assert rarasek.filter_excluded_files(
      files,
      directory: "./src",
      exclude_globs: [],
    )
    == files
}

pub fn find_mutants_preserves_comments_before_operator_test() {
  let source =
    "pub fn add(a: Int, b: Int) -> Int {\n  a\n  // add the numbers\n  +  b\n}\n"

  let assert Ok(mutants) =
    rarasek.find_mutants(in: rarasek.SourceFile(
      path: "src/add.gleam",
      content: source,
    ))

  let assert [mutant, ..] = mutants
  let assert Ok(mutated) = rarasek.apply(mutant, to: source)

  assert mutated
    == "pub fn add(a: Int, b: Int) -> Int {\n  a\n  // add the numbers\n  -  b\n}\n"
}

pub fn find_mutants_preserves_comments_after_operator_test() {
  let source =
    "pub fn add(a: Int, b: Int) -> Int {\n  a + // add the numbers\n    b\n}\n"

  let assert Ok(mutants) =
    rarasek.find_mutants(in: rarasek.SourceFile(
      path: "src/add.gleam",
      content: source,
    ))

  let assert [mutant, ..] = mutants
  let assert Ok(mutated) = rarasek.apply(mutant, to: source)

  assert mutated
    == "pub fn add(a: Int, b: Int) -> Int {\n  a - // add the numbers\n    b\n}\n"
}

fn mutant_lines(source: String) -> List(Int) {
  let assert Ok(mutants) =
    rarasek.find_mutants(in: rarasek.SourceFile(
      path: "src/example.gleam",
      content: source,
    ))

  mutants
  |> list.map(fn(mutant) {
    let #(line, _) = rarasek.line_column(source, mutant.span.start)
    line
  })
  |> list.unique
  |> list.sort(int.compare)
}

pub fn find_mutants_ignores_function_with_directive_test() {
  let source =
    "// rarasek: ignore\n"
    <> "pub fn ignored(a: Int, b: Int) -> Int {\n"
    <> "  a + b\n"
    <> "}\n"
    <> "\n"
    <> "pub fn kept(a: Int, b: Int) -> Int {\n"
    <> "  a + b\n"
    <> "}\n"

  assert mutant_lines(source) == [7]
}

pub fn find_mutants_ignore_directive_skips_to_next_function_through_docs_test() {
  let source =
    "// rarasek: ignore covered elsewhere\n"
    <> "\n"
    <> "/// Documentation.\n"
    <> "pub fn ignored(a: Int, b: Int) -> Int {\n"
    <> "  a + b\n"
    <> "}\n"
    <> "\n"
    <> "pub fn kept(a: Int, b: Int) -> Int {\n"
    <> "  a * b\n"
    <> "}\n"

  assert mutant_lines(source) == [9]
}

pub fn find_mutants_ignore_directive_requires_keyword_boundary_test() {
  let source =
    "// rarasek: ignored\n"
    <> "/// rarasek: ignore\n"
    <> "//// rarasek: ignore\n"
    <> "pub fn kept(a: Int, b: Int) -> Int {\n"
    <> "  a + b\n"
    <> "}\n"

  assert mutant_lines(source) == [5]
}

pub fn find_mutants_does_not_treat_indented_directive_as_comment_test() {
  let source =
    "pub fn first(a: Int, b: Int) -> Int {\n"
    <> "  // rarasek: ignore\n"
    <> "  a + b\n"
    <> "}\n"
    <> "\n"
    <> "pub fn second(a: Int, b: Int) -> Int {\n"
    <> "  a * b\n"
    <> "}\n"

  assert mutant_lines(source) == [3, 7]
}

pub fn find_mutants_ignore_directive_without_function_after_is_noop_test() {
  let source =
    "pub fn kept(a: Int, b: Int) -> Int {\n"
    <> "  a + b\n"
    <> "}\n"
    <> "// rarasek: ignore\n"

  assert mutant_lines(source) == [2]
}

pub fn resolve_timeout_prefers_cli_over_config_test() {
  let configured =
    config.Config(
      timeout: duration.seconds(5),
      exclude_globs: [],
      also_copy: [],
    )

  assert rarasek.resolve_timeout(None, configured) == duration.seconds(5)
  assert rarasek.resolve_timeout(Some(10), configured) == duration.seconds(10)
}

pub fn e2e_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Error(#(2, output)) = fixtures.run_rarasek(root_dir, [])

  assert string.contains(output, "Mutation results:")
  assert string.contains(output, "Missed mutants:")
  assert string.contains(output, "missed src/e2e.gleam:4:5 replace + with -")
}

pub fn e2e_baseline_timeout_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "test/e2e_test.gleam"),
      contents: "import gleeunit\n"
        <> "\n"
        <> "pub fn main() -> Nil {\n"
        <> "  gleeunit.main()\n"
        <> "}\n"
        <> "\n"
        <> "fn forever() -> Nil {\n"
        <> "  forever()\n"
        <> "}\n"
        <> "\n"
        <> "pub fn hangs_test() {\n"
        <> "  forever()\n"
        <> "}\n",
    )

  let assert Error(#(1, output)) =
    fixtures.run_rarasek(root_dir, ["--timeout=1"])

  assert string.contains(output, "Baseline tests timed out:")
}

pub fn e2e_usage_error_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Error(#(1, output)) =
    fixtures.run_rarasek(root_dir, ["--timeout=0"])

  assert string.contains(
    output,
    "timeout must be a positive number of seconds, got 0",
  )
}

pub fn e2e_help_has_no_ansi_when_not_a_terminal_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(output) = fixtures.run_rarasek(root_dir, ["--help"])

  assert string.contains(output, "USAGE:")
  assert !string.contains(output, "\u{1b}[")
}

pub fn e2e_list_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml <> "\n[tool.rarasek]\ntimeout_seconds = 7\n",
    )

  // Make the tests fail to verify that `--list` doesn't run them.
  let test_path = filepath.join(root_dir, "test/e2e_test.gleam")
  let assert Ok(test_source) = simplifile.read(test_path)
  let assert Ok(_) =
    simplifile.write(
      to: test_path,
      contents: string.replace(test_source, each: "== 2", with: "== 3"),
    )

  let assert Ok(output) = fixtures.run_rarasek(root_dir, ["--list"])

  assert string.contains(output, "src/e2e.gleam:4:5 replace + with -")
  assert string.contains(output, "src/e2e.gleam:4:5 replace + with *")
  assert string.contains(output, "src/e2e.gleam:4:5 replace + with /")
  assert !string.contains(output, "Mutation results:")

  let assert Ok(False) =
    simplifile.is_directory(filepath.join(root_dir, ".rarasek"))
}

pub fn e2e_list_reports_all_parse_failures_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/broken_one.gleam"),
      contents: "\u{feff}pub fn broken_one() -> Int {\n  1 + 1\n}\n",
    )

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/broken_two.gleam"),
      contents: "\u{feff}pub fn broken_two() -> Int {\n  1 + 1\n}\n",
    )

  let assert Error(#(1, output)) = fixtures.run_rarasek(root_dir, ["--list"])

  assert string.contains(
    output,
    "Could not parse the following Gleam source files:",
  )
  assert string.contains(output, "src/broken_one.gleam:")
  assert string.contains(output, "src/broken_two.gleam:")
  assert string.contains(output, "unexpected token")
}

pub fn e2e_source_parse_failure_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/broken.gleam"),
      contents: "\u{feff}pub fn broken() -> Int {\n  1 + 1\n}\n",
    )

  let assert Error(#(1, output)) = fixtures.run_rarasek(root_dir, [])

  assert string.contains(
    output,
    "Could not parse the following Gleam source files:",
  )
  assert string.contains(output, "src/broken.gleam:")
}

pub fn e2e_list_excludes_files_with_parse_errors_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/broken.gleam"),
      contents: "\u{feff}pub fn broken() -> Int {\n  1 + 1\n}\n",
    )

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml
        <> "\n[tool.rarasek]\nexclude_globs = [\"src/broken.gleam\"]\n",
    )

  let assert Ok(output) = fixtures.run_rarasek(root_dir, ["--list"])

  assert string.contains(output, "src/e2e.gleam:4:5 replace + with -")
  assert !string.contains(output, "Could not parse")
}

pub fn e2e_list_excludes_configured_globs_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/excluded.gleam"),
      contents: "pub fn excluded() -> Int {\n  1 + 1\n}\n",
    )

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(root_dir, "src/generated"))

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/generated/nested.gleam"),
      contents: "pub fn nested() -> Int {\n  1 + 1\n}\n",
    )

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml
        <> "\n[tool.rarasek]\nexclude_globs = [\"src/excluded.gleam\", \"src/generated/**\"]\n",
    )

  let assert Ok(output) = fixtures.run_rarasek(root_dir, ["--list"])

  assert string.contains(output, "src/e2e.gleam:4:5 replace + with -")
  assert !string.contains(output, "excluded.gleam")
  assert !string.contains(output, "nested.gleam")
}

pub fn e2e_list_respects_ignore_directive_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/ignored.gleam"),
      contents: "// rarasek: ignore\n"
        <> "pub fn ignored(a: Int, b: Int) -> Int {\n"
        <> "  a + b\n"
        <> "}\n",
    )

  let assert Ok(output) = fixtures.run_rarasek(root_dir, ["--list"])

  assert string.contains(output, "src/e2e.gleam:4:5 replace + with -")
  assert !string.contains(output, "ignored.gleam")
}

pub fn e2e_invalid_config_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml <> "\n[tool.rarasek]\ntimeout_seconds = 0\n",
    )

  let assert Error(#(1, output)) = fixtures.run_rarasek(root_dir, [])

  assert string.contains(output, "Invalid configuration")
  assert string.contains(
    output,
    "timeout_seconds must be a positive integer, got 0",
  )
}

pub fn e2e_missing_also_copy_path_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml
        <> "\n[tool.rarasek]\nalso_copy = [\"missing.txt\"]\n",
    )

  let assert Error(#(1, output)) = fixtures.run_rarasek(root_dir, [])

  assert string.contains(output, "Cannot copy")
  assert string.contains(output, "missing.txt")
}

pub fn exit_code_test() {
  let mutant =
    rarasek.Mutant(
      source_file: rarasek.SourceFile(
        path: "src/example.gleam",
        content: "pub fn add(a, b) { a + b }",
      ),
      span: glance.Span(23, 24),
      mutation: rarasek.ReplaceBinaryOperator(
        from: rarasek.Add(rarasek.IntKind),
        to: rarasek.Subtract(rarasek.IntKind),
      ),
    )

  assert rarasek.exit_code_for_outcomes([]) == 0
  assert rarasek.exit_code_for_outcomes([rarasek.Caught(mutant)]) == 0
  assert rarasek.exit_code_for_outcomes([rarasek.Unviable(mutant)]) == 0
  assert rarasek.exit_code_for_outcomes([rarasek.Missed(mutant)]) == 2
  assert rarasek.exit_code_for_outcomes([rarasek.Timeout(mutant)]) == 2
  assert rarasek.exit_code_for_outcomes([
      rarasek.Caught(mutant),
      rarasek.Missed(mutant),
    ])
    == 2
  assert rarasek.exit_code_for_outcomes([
      rarasek.Caught(mutant),
      rarasek.Timeout(mutant),
    ])
    == 2
}

pub fn mutate_one_invalid_span_leaves_source_unchanged_test() {
  use dir <- temporary.create(temporary.directory())
  let source_path = filepath.join(dir, "source.gleam")
  let source = "pub fn add(a, b) { a + b }\n"
  let assert Ok(_) = simplifile.write(to: source_path, contents: source)

  let mutant =
    rarasek.Mutant(
      source_file: rarasek.SourceFile(path: source_path, content: source),
      span: glance.Span(100, 101),
      mutation: rarasek.ReplaceBinaryOperator(
        from: rarasek.Add(rarasek.IntKind),
        to: rarasek.Subtract(rarasek.IntKind),
      ),
    )

  let #(line, column) = rarasek.line_column(source, 100)
  assert rarasek.mutate_one(dir, mutant, 3000)
    == Error(rarasek_error.CannotApplyMutation(
      path: source_path,
      line:,
      column:,
      mutation: "replace + with -",
    ))

  let assert Ok(contents) = simplifile.read(source_path)
  assert contents == source
}

pub fn mutate_one_write_failure_returns_error_test() {
  use dir <- temporary.create(temporary.directory())
  // A directory cannot be written as a source file.
  let source_path = dir
  let source = "pub fn add(a, b) { a + b }\n"

  let mutant =
    rarasek.Mutant(
      source_file: rarasek.SourceFile(path: source_path, content: source),
      span: glance.Span(23, 24),
      mutation: rarasek.ReplaceBinaryOperator(
        from: rarasek.Add(rarasek.IntKind),
        to: rarasek.Subtract(rarasek.IntKind),
      ),
    )

  let assert Error(rarasek_error.CannotWriteMutatedSource(path:, ..)) =
    rarasek.mutate_one(dir, mutant, 3000)
  assert path == source_path
}

pub fn mutate_one_times_out_and_restores_source_test() {
  use root_dir <- fixtures.with_project("./fixtures/sanity_project")

  let source_path = filepath.join(root_dir, "src/sanity.gleam")
  let source =
    "pub fn countdown(n: Int) -> Int {\n"
    <> "  case n > 0 {\n"
    <> "    True -> countdown(n - 1)\n"
    <> "    False -> 0\n"
    <> "  }\n"
    <> "}\n"

  let assert Ok(_) = simplifile.write(to: source_path, contents: source)

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "test/sanity_test.gleam"),
      contents: "import gleeunit\n"
        <> "import sanity\n\n"
        <> "pub fn main() -> Nil {\n"
        <> "  gleeunit.main()\n"
        <> "}\n\n"
        <> "pub fn countdown_test() {\n"
        <> "  sanity.countdown(10) == 0\n"
        <> "}\n",
    )

  let assert Ok(mutants) =
    rarasek.find_mutants(in: rarasek.SourceFile(
      path: source_path,
      content: source,
    ))

  let loop_mutants =
    list.filter(mutants, fn(mutant) {
      case mutant.mutation {
        rarasek.ReplaceBinaryOperator(
          from: rarasek.Subtract(rarasek.IntKind),
          to: rarasek.Add(rarasek.IntKind),
        ) -> True
        _ -> False
      }
    })

  let assert [mutant] = loop_mutants

  let assert Ok(outcome) = rarasek.mutate_one(root_dir, mutant, 3000)

  let assert rarasek.Timeout(timed_out_mutant) = outcome
  assert timed_out_mutant == mutant

  let assert Ok(restored) = simplifile.read(source_path)
  assert restored == source
}
