import filepath
import fixtures
import glance
import gleam/list
import rarasek/error as rarasek_error
import rarasek/mutant.{Add, IntKind, Mutant, ReplaceBinaryOperator, Subtract}
import rarasek/mutant_runner.{Timeout}
import rarasek/source_file.{SourceFile}
import simplifile
import temporary

pub fn mutate_one_invalid_span_leaves_source_unchanged_test() {
  use dir <- temporary.create(temporary.directory())
  let source_path = filepath.join(dir, "source.gleam")
  let source = "pub fn add(a, b) { a + b }\n"
  let assert Ok(_) = simplifile.write(to: source_path, contents: source)

  let mutant =
    Mutant(
      source_file: SourceFile(path: source_path, content: source),
      span: glance.Span(100, 101),
      mutation: ReplaceBinaryOperator(from: Add(IntKind), to: Subtract(IntKind)),
    )

  let #(line, column) = mutant.line_column(source, 100)
  assert mutant_runner.mutate_one(dir, mutant, 3000)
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
    Mutant(
      source_file: SourceFile(path: source_path, content: source),
      span: glance.Span(23, 24),
      mutation: ReplaceBinaryOperator(from: Add(IntKind), to: Subtract(IntKind)),
    )

  let assert Error(rarasek_error.CannotWriteMutatedSource(path:, ..)) =
    mutant_runner.mutate_one(dir, mutant, 3000)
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
    mutant.find_mutants(in: SourceFile(path: source_path, content: source))

  let loop_mutants =
    list.filter(mutants, fn(mutant) {
      case mutant.mutation {
        ReplaceBinaryOperator(from: Subtract(IntKind), to: Add(IntKind)) -> True
        _ -> False
      }
    })

  let assert [mutant] = loop_mutants

  let assert Ok(outcome) = mutant_runner.mutate_one(root_dir, mutant, 3000)

  let assert Timeout(timed_out_mutant) = outcome
  assert timed_out_mutant == mutant

  let assert Ok(restored) = simplifile.read(source_path)
  assert restored == source
}
