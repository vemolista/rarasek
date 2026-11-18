import filepath
import gleam/io
import gleam/list
import gleam/string
import gleeunit
import rarasek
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

pub fn some_e2e_test() {
  use root_dir <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.copy_directory(at: "./fixtures/sanity_project", to: root_dir)

  let assert Ok(_) = rarasek.copy_project(root_dir)

  let assert Ok(files) = rarasek.gather_gleam_files(root_dir <> "/src")
  // echo files

  let mutants =
    list.fold(over: files, from: [], with: fn(acc, file) {
      let assert Ok(source) = simplifile.read(from: file)
      let mutants =
        rarasek.find_mutants(in: rarasek.SourceFile(path: file, content: source))

      list.prepend(acc, mutants)
    })
    |> list.flatten

  // echo mutants

  let assert Ok(mutant) = list.first(mutants)

  let outcome = rarasek.mutate_one(root_dir, mutant)
  assert outcome == rarasek.Caught(mutant)
}

pub fn some_other_e2e_test() {
  use root_dir <- temporary.create(temporary.directory())

  let assert Ok(_) =
    simplifile.copy_directory(at: "./fixtures/sanity_project", to: root_dir)

  let assert Ok(_) = rarasek.copy_project(root_dir)

  let assert Ok(files) = rarasek.gather_gleam_files(root_dir <> "/src")

  let mutants =
    list.fold(over: files, from: [], with: fn(acc, file) {
      let assert Ok(source) = simplifile.read(from: file)
      let mutants =
        rarasek.find_mutants(in: rarasek.SourceFile(path: file, content: source))

      list.prepend(acc, mutants)
    })
    |> list.flatten

  let outcomes = rarasek.mutate(root_dir, mutants)

  assert list.length(outcomes) == 2
  assert list.filter(outcomes, fn(outcome) {
      outcome == rarasek.Missed(outcome.mutant)
    })
    |> list.length
    == 1
  assert list.filter(outcomes, fn(outcome) {
      outcome == rarasek.Caught(outcome.mutant)
    })
    |> list.length
    == 1

  io.println(rarasek.report(outcomes))
}
