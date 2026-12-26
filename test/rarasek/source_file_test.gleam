import filepath
import gleam/list
import gleam/string
import rarasek/source_file
import temporary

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

  let assert Ok(result) = source_file.gather_gleam_files(dir)
  assert result
    |> list.map(filepath.base_name)
    |> list.filter(fn(file) {
      string.starts_with(file, "file1") || string.starts_with(file, "file3")
    })
    |> list.length
    == 2
}

pub fn select_files_test() {
  let main =
    source_file.SourceFile(path: "/project/src/main.gleam", content: "")
  let generated_a =
    source_file.SourceFile(path: "/project/src/generated/a.gleam", content: "")
  let generated_b =
    source_file.SourceFile(
      path: "/project/src/generated/deep/b.gleam",
      content: "",
    )
  let files = [main, generated_a, generated_b]

  assert source_file.select_files(
      files,
      directory: "/project/src",
      selected_patterns: [],
    )
    == Ok(files)

  assert source_file.select_files(
      files,
      directory: "/project/src",
      selected_patterns: ["src/main.gleam"],
    )
    == Ok([main])

  assert source_file.select_files(
      files,
      directory: "/project/src",
      selected_patterns: ["src/generated/**/*.gleam"],
    )
    == Ok([generated_a, generated_b])

  assert source_file.select_files(
      files,
      directory: "/project/src",
      selected_patterns: ["*.gleam"],
    )
    == Ok([main])

  assert source_file.select_files(
      files,
      directory: "/project/src",
      selected_patterns: ["src/main.gleam", "src/missing.gleam"],
    )
    == Error(["src/missing.gleam"])
}

pub fn filter_excluded_files_test() {
  let files = [
    "./src/main.gleam",
    "./src/generated/a.gleam",
    "./src/generated/deep/b.gleam",
    "./src/keep.gleam",
    "./src/keep_ffi.gleam",
  ]

  assert source_file.filter_excluded_files(
      files,
      directory: "./src",
      exclude_globs: ["src/generated/**", "**/*_ffi.gleam"],
    )
    == ["./src/main.gleam", "./src/keep.gleam"]

  assert source_file.filter_excluded_files(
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

  assert source_file.filter_excluded_files(
      files,
      directory: "./src",
      exclude_globs: [],
    )
    == files
}
