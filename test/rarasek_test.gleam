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
import rarasek/glob
import shellout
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

pub fn glob_matches_test() {
  assert glob.matches("src/main.gleam", "src/main.gleam")
  assert !glob.matches("src/main.gleam", "src/other.gleam")

  assert glob.matches("src/*.gleam", "src/main.gleam")
  assert !glob.matches("src/*.gleam", "src/nested/main.gleam")

  assert glob.matches("src/**/*.gleam", "src/main.gleam")
  assert glob.matches("src/**/*.gleam", "src/nested/main.gleam")
  assert glob.matches("src/**/*.gleam", "src/a/b/main.gleam")
  assert !glob.matches("src/**/*.gleam", "test/main.gleam")

  assert glob.matches("**/main.gleam", "main.gleam")
  assert glob.matches("**/main.gleam", "src/nested/main.gleam")
  assert !glob.matches("**/main.gleam", "src/nested/remain.gleam")

  assert glob.matches("src/mod?.gleam", "src/mod1.gleam")
  assert !glob.matches("src/mod?.gleam", "src/mod12.gleam")

  assert glob.matches("src/[ab].gleam", "src/a.gleam")
  assert !glob.matches("src/[ab].gleam", "src/c.gleam")
  assert glob.matches("src/[!ab].gleam", "src/c.gleam")
  assert !glob.matches("src/[!ab].gleam", "src/a.gleam")
  assert glob.matches("src/[a-z].gleam", "src/m.gleam")

  assert glob.matches("src/*.gleam", "./src/main.gleam")
  assert glob.matches("src\\*.gleam", "src/main.gleam")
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

fn write_project(
  root root: String,
  gleam_toml gleam_toml_contents: String,
  manifest_toml manifest_toml_contents: String,
) {
  let assert Ok(_) = simplifile.create_directory_all(filepath.join(root, "src"))

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(root, "test"))

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root, "gleam.toml"),
      contents: gleam_toml_contents,
    )

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root, "manifest.toml"),
      contents: manifest_toml_contents,
    )

  Nil
}

pub fn rewrite_relative_dependencies_test() {
  use root <- temporary.create(temporary.directory())

  let gleam_toml =
    "
name = \"e2e\"
version = \"1.0.0\"

[dependencies]
gleam_stdlib = \">= 1.0.0 and < 2.0.0\"
shared = { path = \"../shared\" }
absolute_shared = { path = \"/opt/shared\" }

[dev_dependencies]
gleeunit = \">= 1.0.0 and < 2.0.0\"
rarasek = { path = \"../../\" }
"

  let manifest_toml =
    "
packages = [
  { name = \"rarasek\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"../..\" },
  { name = \"absolute_shared\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"/opt/shared\" },
]

[requirements]
rarasek = { path = \"../../\" }
"

  write_project(root:, gleam_toml:, manifest_toml:)

  let assert Ok(project) = rarasek.load_project(root)
  let copy_path = filepath.join(root, ".rarasek")

  let assert Ok(#(rewritten_gleam_toml, rewritten_manifest_toml)) =
    rarasek.rewrite_relative_dependencies(project:, target: copy_path)

  let assert Ok(resolved_copy_path) = simplifile.resolve(copy_path)

  let expected_absolute_path =
    list.repeat("..", list.length(filepath.split(resolved_copy_path)) - 1)
    |> list.append(["opt", "shared"])
    |> string.join("/")

  assert string.contains(
    rewritten_gleam_toml,
    "shared = { path = \"../../shared\" }",
  )
  assert string.contains(
    rewritten_gleam_toml,
    "absolute_shared = { path = \"" <> expected_absolute_path <> "\" }",
  )
  assert string.contains(
    rewritten_gleam_toml,
    "rarasek = { path = \"../../..\" }",
  )

  assert string.contains(rewritten_manifest_toml, "path = \"../../..\"")
  assert string.contains(
    rewritten_manifest_toml,
    "path = \"" <> expected_absolute_path <> "\"",
  )
}

pub fn rewrite_relative_dependencies_handles_hyphenated_dev_dependencies_test() {
  use root <- temporary.create(temporary.directory())

  let gleam_toml =
    "
name = \"hyphenated\"
version = \"1.0.0\"

[dev-dependencies]
rarasek = { path = \"../../\" }
"

  write_project(root:, gleam_toml:, manifest_toml: "packages = []\n")

  let assert Ok(project) = rarasek.load_project(root)
  let copy_path = filepath.join(root, ".rarasek")

  let assert Ok(#(rewritten_gleam_toml, _)) =
    rarasek.rewrite_relative_dependencies(project:, target: copy_path)

  assert string.contains(
    rewritten_gleam_toml,
    "rarasek = { path = \"../../..\" }",
  )
}

pub fn load_project_test() {
  let assert Ok(project) = rarasek.load_project("./fixtures/sanity_project")
  assert project.config.timeout == config.default_timeout()
  assert project.config.exclude_globs == []
  assert project.config.also_copy == []
}

pub fn load_project_reads_tool_rarasek_config_test() {
  use root <- temporary.create(temporary.directory())

  write_project(
    root:,
    gleam_toml: "name = \"configured\"\nversion = \"1.0.0\"\n\n[tool.rarasek]\ntimeout_seconds = 7\nexclude_globs = [\"src/generated/**\", \"**/*_ffi.gleam\"]\nalso_copy = [\"fixtures\", \"config/settings.json\"]\n",
    manifest_toml: "packages = []\n",
  )

  let assert Ok(project) = rarasek.load_project(root)
  assert project.config.timeout == duration.seconds(7)
  assert project.config.exclude_globs
    == [
      "src/generated/**",
      "**/*_ffi.gleam",
    ]
  assert project.config.also_copy
    == [
      "fixtures",
      "config/settings.json",
    ]
}

pub fn load_project_rejects_invalid_tool_rarasek_config_test() {
  use root <- temporary.create(temporary.directory())
  let gleam_toml_path = filepath.join(root, "gleam.toml")
  let manifest_toml = "packages = []\n"

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\ntimeout_seconds = 0\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(path:, reason:)) =
    rarasek.load_project(root)
  assert path == gleam_toml_path
  assert string.contains(
    reason,
    "timeout_seconds must be a positive integer, got 0",
  )

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\ntimeout_seconds = \"10\"\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(reason, "timeout_seconds must be Int, got String")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nexclude_globs = \"src/**\"\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(reason, "exclude_globs must be Array, got String")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nexclude_globs = [\"src/**\", 1]\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(reason, "exclude_globs must be an array of strings")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool]\nrarasek = \"nope\"\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(reason, "[tool.rarasek] must be a table")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nalso_copy = \"fixtures\"\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(reason, "also_copy must be Array, got String")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nalso_copy = [\"fixtures\", 1]\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(reason, "also_copy must be an array of strings")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nalso_copy = [\"../outside\"]\n",
    manifest_toml:,
  )
  let assert Error(rarasek.InvalidConfig(reason:, ..)) =
    rarasek.load_project(root)
  assert string.contains(
    reason,
    "also_copy paths must be relative to the project root",
  )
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

pub fn load_project_reports_missing_manifest_test() {
  use root <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root, "gleam.toml"),
      contents: "name = \"missing_manifest\"\n",
    )

  let assert Ok(_) = simplifile.create_directory_all(filepath.join(root, "src"))

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(root, "test"))

  let assert Error(rarasek.CannotReadProjectFile(path:, reason:)) =
    rarasek.load_project(root)

  assert path == filepath.join(root, "manifest.toml")
  assert reason == simplifile.Enoent
}

pub fn setup_mutation_project_rewrites_manifest_path_dependencies_test() {
  use workspace <- temporary.create(temporary.directory())

  let project_root = filepath.join(workspace, "project")
  let copy_path = filepath.join(project_root, ".rarasek")

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(project_root, "src"))

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(project_root, "test"))

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(project_root, "gleam.toml"),
      contents: "name = \"project\"\nversion = \"1.0.0\"\n\n[dependencies]\nshared = { path = \"../shared\" }\n",
    )

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(project_root, "manifest.toml"),
      contents: "packages = [\n  { name = \"shared\", version = \"1.0.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"../shared\" },\n]\n\n[requirements]\nshared = { path = \"../shared\" }\n",
    )

  let assert Ok(project) = rarasek.load_project(project_root)
  let assert Ok(Nil) =
    rarasek.setup_mutation_project(project_root, project.config.also_copy)

  let assert Ok(#(gleam_toml, manifest_toml)) =
    rarasek.rewrite_relative_dependencies(project:, target: copy_path)

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(copy_path, "gleam.toml"),
      contents: gleam_toml,
    )

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(copy_path, "manifest.toml"),
      contents: manifest_toml,
    )

  let assert Ok(copied_gleam_toml) =
    simplifile.read(filepath.join(copy_path, "gleam.toml"))

  let assert Ok(copied_manifest_toml) =
    simplifile.read(filepath.join(copy_path, "manifest.toml"))

  assert string.contains(
    copied_gleam_toml,
    "shared = { path = \"../../shared\" }",
  )
  assert string.contains(copied_manifest_toml, "path = \"../../shared\"")
}

pub fn load_project_requires_src_and_test_directories_test() {
  use root <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root, "gleam.toml"),
      contents: "name = \"missing_directories\"\n",
    )

  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root, "manifest.toml"),
      contents: "packages = []\n",
    )

  let assert Error(rarasek.CannotFindProjectDirectory(path: missing_src)) =
    rarasek.load_project(root)

  assert missing_src == filepath.join(root, "src")

  let assert Ok(_) = simplifile.create_directory_all(filepath.join(root, "src"))

  let assert Error(rarasek.CannotFindProjectDirectory(path: missing_test)) =
    rarasek.load_project(root)

  assert missing_test == filepath.join(root, "test")
}

pub fn setup_mutation_project_test() {
  use root_dir <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.copy_directory(at: "./fixtures/sanity_project", to: root_dir)

  // The first setup runs without an existing `.rarasek` folder.
  let assert Ok(Nil) = rarasek.setup_mutation_project(root_dir, [])

  // A second setup replaces the stale `.rarasek` folder.
  let assert Ok(Nil) = rarasek.setup_mutation_project(root_dir, [])

  let assert Ok(files) =
    rarasek.gather_gleam_files(filepath.join(root_dir, ".rarasek/src"))

  assert !list.is_empty(files)
}

pub fn setup_mutation_project_copies_also_copy_paths_test() {
  use root_dir <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.copy_directory(at: "./fixtures/sanity_project", to: root_dir)

  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(root_dir, "fixtures/nested"))
  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "fixtures/nested/data.txt"),
      contents: "fixture data",
    )
  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "extra.txt"),
      contents: "extra file",
    )
  let assert Ok(_) =
    simplifile.create_directory_all(filepath.join(root_dir, "config"))
  let assert Ok(_) =
    simplifile.write(
      to: filepath.join(root_dir, "config/settings.json"),
      contents: "{}",
    )

  let assert Ok(Nil) =
    rarasek.setup_mutation_project(root_dir, [
      "fixtures",
      "extra.txt",
      "config/settings.json",
    ])

  let assert Ok(copied_fixture) =
    simplifile.read(filepath.join(root_dir, ".rarasek/fixtures/nested/data.txt"))
  let assert Ok(copied_extra) =
    simplifile.read(filepath.join(root_dir, ".rarasek/extra.txt"))
  let assert Ok(copied_settings) =
    simplifile.read(filepath.join(root_dir, ".rarasek/config/settings.json"))

  assert copied_fixture == "fixture data"
  assert copied_extra == "extra file"
  assert copied_settings == "{}"
}

pub fn setup_mutation_project_reports_missing_also_copy_path_test() {
  use root_dir <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.copy_directory(at: "./fixtures/sanity_project", to: root_dir)

  let assert Error(rarasek.CannotSetupMutationProject(detail: detail, ..)) =
    rarasek.setup_mutation_project(root_dir, ["missing.txt"])

  assert string.contains(detail, "missing.txt")
}

pub fn e2e_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Error(#(2, output)) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek"],
      in: root_dir,
      opt: [],
    )

  assert string.contains(output, "Mutation results:")
  assert string.contains(output, "Missed mutants:")
  assert string.contains(output, "missed src/e2e.gleam:4:5 replace + with -")
}

pub fn e2e_usage_error_exits_with_1_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Error(#(1, output)) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--timeout=0"],
      in: root_dir,
      opt: [],
    )

  assert string.contains(
    output,
    "timeout must be a positive number of seconds, got 0",
  )
}

pub fn e2e_help_has_no_ansi_when_not_a_terminal_test() {
  use root_dir <- fixtures.with_project("./fixtures/e2e")

  let assert Ok(output) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--help"],
      in: root_dir,
      opt: [],
    )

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

  let assert Ok(output) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--list"],
      in: root_dir,
      opt: [],
    )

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

  let assert Error(#(1, output)) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--list"],
      in: root_dir,
      opt: [],
    )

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

  let assert Error(#(1, output)) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek"],
      in: root_dir,
      opt: [],
    )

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

  let assert Ok(output) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--list"],
      in: root_dir,
      opt: [],
    )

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

  let assert Ok(output) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--list"],
      in: root_dir,
      opt: [],
    )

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

  let assert Ok(output) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek", "--", "--list"],
      in: root_dir,
      opt: [],
    )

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

  let assert Error(#(1, output)) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek"],
      in: root_dir,
      opt: [],
    )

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

  let assert Error(#(1, output)) =
    shellout.command(
      "gleam",
      with: ["run", "-m", "rarasek"],
      in: root_dir,
      opt: [],
    )

  assert string.contains(output, "Cannot copy additional path missing.txt")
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

  let outcome = rarasek.mutate_one(root_dir, mutant, 3000)

  let assert rarasek.Timeout(timed_out_mutant) = outcome
  assert timed_out_mutant == mutant

  let assert Ok(restored) = simplifile.read(source_path)
  assert restored == source
}
