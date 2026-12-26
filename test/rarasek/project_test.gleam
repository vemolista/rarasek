import filepath
import gleam/list
import gleam/string
import gleam/time/duration
import rarasek/config
import rarasek/error as err
import rarasek/project as proj
import simplifile
import temporary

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
  let copy_path = filepath.join(root, ".rarasek")

  write_project(
    root:,
    gleam_toml: "
name = \"e2e\"
version = \"1.0.0\"

[dependencies]
gleam_stdlib = \">= 1.0.0 and < 2.0.0\"
shared = { path = \"../shared\" }
absolute_shared = { path = \"/opt/shared\" }

[dev_dependencies]
gleeunit = \">= 1.0.0 and < 2.0.0\"
rarasek = { path = \"../../\" }
",
    manifest_toml: "
packages = [
  { name = \"rarasek\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"../../\" },
  { name = \"absolute_shared\", version = \"0.1.0\", build_tools = [\"gleam\"], requirements = [], source = \"local\", path = \"/opt/shared\" },
]

[requirements]
rarasek = { path = \"../../\" }
",
  )

  let assert Ok(project) = proj.load(root)

  let assert Ok(#(rewritten_gleam_toml, rewritten_manifest_toml)) =
    proj.rewrite_relative_dependencies(project:, target: copy_path)

  let expected_absolute =
    string.repeat("../", list.length(filepath.split(copy_path)) - 1)
    <> "opt/shared"

  assert string.contains(
    rewritten_gleam_toml,
    "shared = { path = \"../../shared\" }",
  )
  assert string.contains(
    rewritten_gleam_toml,
    "absolute_shared = { path = \"" <> expected_absolute <> "\" }",
  )
  assert string.contains(
    rewritten_gleam_toml,
    "rarasek = { path = \"../../..\" }",
  )

  assert string.contains(rewritten_manifest_toml, "path = \"../../..\"")
  assert string.contains(
    rewritten_manifest_toml,
    "path = \"" <> expected_absolute <> "\"",
  )
}

pub fn rewrite_relative_dependencies_handles_hyphenated_dev_dependencies_test() {
  use root <- temporary.create(temporary.directory())
  let copy_path = filepath.join(root, ".rarasek")

  write_project(
    root:,
    gleam_toml: "
name = \"hyphenated\"
version = \"1.0.0\"

[dev-dependencies]
rarasek = { path = \"../../\" }
",
    manifest_toml: "packages = []\n",
  )

  let assert Ok(project) = proj.load(root)

  let assert Ok(#(rewritten_gleam_toml, _)) =
    proj.rewrite_relative_dependencies(project:, target: copy_path)

  assert string.contains(
    rewritten_gleam_toml,
    "rarasek = { path = \"../../..\" }",
  )
}

pub fn load_project_test() {
  let assert Ok(project) = proj.load("./fixtures/sanity_project")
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

  let assert Ok(project) = proj.load(root)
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
  let assert Error(err.InvalidConfig(path:, reason:)) = proj.load(root)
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
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(reason, "timeout_seconds must be Int, got String")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nexclude_globs = \"src/**\"\n",
    manifest_toml:,
  )
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(reason, "exclude_globs must be Array, got String")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nexclude_globs = [\"src/**\", 1]\n",
    manifest_toml:,
  )
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(reason, "exclude_globs must be an array of strings")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool]\nrarasek = \"nope\"\n",
    manifest_toml:,
  )
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(reason, "[tool.rarasek] must be a table")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nalso_copy = \"fixtures\"\n",
    manifest_toml:,
  )
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(reason, "also_copy must be Array, got String")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nalso_copy = [\"fixtures\", 1]\n",
    manifest_toml:,
  )
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(reason, "also_copy must be an array of strings")

  write_project(
    root:,
    gleam_toml: "name = \"invalid\"\n\n[tool.rarasek]\nalso_copy = [\"../outside\"]\n",
    manifest_toml:,
  )
  let assert Error(err.InvalidConfig(reason:, ..)) = proj.load(root)
  assert string.contains(
    reason,
    "also_copy paths must be relative to the project root",
  )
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

  let assert Error(err.CannotReadProjectFile(path:, reason:)) = proj.load(root)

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

  let assert Ok(project) = proj.load(project_root)
  let assert Ok(setup_copy_path) = proj.setup_for_mutation(project)
  assert setup_copy_path == copy_path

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

  let assert Error(err.CannotFindProjectDirectory(path: missing_src)) =
    proj.load(root)

  assert missing_src == filepath.join(root, "src")

  let assert Ok(_) = simplifile.create_directory_all(filepath.join(root, "src"))

  let assert Error(err.CannotFindProjectDirectory(path: missing_test)) =
    proj.load(root)

  assert missing_test == filepath.join(root, "test")
}

pub fn setup_mutation_project_test() {
  use root_dir <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.copy_directory(at: "./fixtures/sanity_project", to: root_dir)

  let assert Ok(project) = proj.load(root_dir)

  // The first setup runs without an existing `.rarasek` folder.
  let assert Ok(_) = proj.setup_for_mutation(project)

  // A second setup replaces the stale `.rarasek` folder.
  let assert Ok(_) = proj.setup_for_mutation(project)

  let assert Ok(is_file) =
    simplifile.is_file(filepath.join(root_dir, ".rarasek/src/sanity.gleam"))
  assert is_file
}

pub fn copy_plan_includes_project_files_and_also_copy_entries_test() {
  let plan =
    proj.copy_plan(root: "/repo", target: "/repo/.rarasek", also_copy: [
      proj.AlsoCopyDirectory(path: "fixtures"),
      proj.AlsoCopyFile(path: "config/settings.json"),
    ])

  assert plan
    == [
      proj.CopyDirectory(from: "/repo/src", to: "/repo/.rarasek/src"),
      proj.CopyDirectory(from: "/repo/test", to: "/repo/.rarasek/test"),
      proj.CopyFile(from: "/repo/gleam.toml", to: "/repo/.rarasek/gleam.toml"),
      proj.CopyFile(
        from: "/repo/manifest.toml",
        to: "/repo/.rarasek/manifest.toml",
      ),
      proj.CopyDirectoryIfExists(
        from: "/repo/build/packages",
        to: "/repo/.rarasek/build/packages",
      ),
      proj.CopyDirectory(from: "/repo/fixtures", to: "/repo/.rarasek/fixtures"),
      proj.CopyFile(
        from: "/repo/config/settings.json",
        to: "/repo/.rarasek/config/settings.json",
      ),
    ]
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

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml
        <> "\n[tool.rarasek]\nalso_copy = [\"fixtures\", \"extra.txt\", \"config/settings.json\"]\n",
    )

  let assert Ok(project) = proj.load(root_dir)
  let assert Ok(_) = proj.setup_for_mutation(project)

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

  let gleam_toml_path = filepath.join(root_dir, "gleam.toml")
  let assert Ok(gleam_toml) = simplifile.read(gleam_toml_path)
  let assert Ok(_) =
    simplifile.write(
      to: gleam_toml_path,
      contents: gleam_toml
        <> "\n[tool.rarasek]\nalso_copy = [\"missing.txt\"]\n",
    )

  let assert Ok(project) = proj.load(root_dir)
  let assert Error(err.CannotSetupMutationProject(detail: detail, ..)) =
    proj.setup_for_mutation(project)

  assert string.contains(detail, "missing.txt")
}
