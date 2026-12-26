import filepath
import fixtures
import gleam/option.{None, Some}
import gleam/string
import gleam/time/duration
import gleeunit
import rarasek
import rarasek/config
import simplifile

pub fn main() -> Nil {
  gleeunit.main()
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

pub fn e2e_list_file_flag_filters_with_comma_separated_globs_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/other.gleam"),
      contents: "pub fn other(a: Int, b: Int) -> Int {\n  a - b\n}\n",
    )

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(root_dir, "src/generated"))

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/generated/nested.gleam"),
      contents: "pub fn nested(a: Int, b: Int) -> Int {\n  a * b\n}\n",
    )

  let assert Ok(output) =
    fixtures.run_rarasek(root_dir, ["--list", "--file=src/e2e.gleam"])

  assert string.contains(output, "src/e2e.gleam:4:5 replace + with -")
  assert !string.contains(output, "other.gleam")
  assert !string.contains(output, "nested.gleam")

  let assert Ok(output) =
    fixtures.run_rarasek(root_dir, [
      "--list",
      "--file=src/other.gleam,src/generated/*.gleam",
    ])

  assert !string.contains(output, "e2e.gleam")
  assert string.contains(output, "src/other.gleam:2:5 replace - with +")
  assert string.contains(
    output,
    "src/generated/nested.gleam:2:5 replace * with +",
  )
}

pub fn e2e_file_flag_limits_mutation_run_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "src/other.gleam"),
      contents: "pub fn other(a: Int, b: Int) -> Int {\n  a - b\n}\n",
    )

  let assert Error(#(2, output)) =
    fixtures.run_rarasek(root_dir, ["--file=src/e2e.gleam"])

  assert string.contains(output, "missed src/e2e.gleam:4:5 replace + with -")
  assert !string.contains(output, "other.gleam")
}

pub fn e2e_list_unmatched_file_flag_glob_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Error(#(1, output)) =
    fixtures.run_rarasek(root_dir, [
      "--list",
      "--file=src/missing/*.gleam",
    ])

  assert string.contains(output, "Could not find source files matching:")
  assert string.contains(output, "src/missing/*.gleam")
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
