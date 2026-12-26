import filepath
import fixtures
import glance
import gleam/int
import gleam/list
import rarasek/error as rarasek_error
import rarasek/mutant.{
  Add, IntKind, Mutant, ReplaceBinaryOperator, Subtract, Timeout,
}
import rarasek/source_file.{SourceFile}
import simplifile
import temporary

pub fn find_mutants_preserves_comments_before_operator_test() {
  let source =
    "pub fn add(a: Int, b: Int) -> Int {\n  a\n  // add the numbers\n  +  b\n}\n"

  let assert Ok(mutants) =
    mutant.find_mutants(in: SourceFile(path: "src/add.gleam", content: source))

  let assert [mutant, ..] = mutants
  let assert Ok(mutated) = mutant.apply(mutant, to: source)

  assert mutated
    == "pub fn add(a: Int, b: Int) -> Int {\n  a\n  // add the numbers\n  -  b\n}\n"
}

pub fn find_mutants_preserves_comments_after_operator_test() {
  let source =
    "pub fn add(a: Int, b: Int) -> Int {\n  a + // add the numbers\n    b\n}\n"

  let assert Ok(mutants) =
    mutant.find_mutants(in: SourceFile(path: "src/add.gleam", content: source))

  let assert [mutant, ..] = mutants
  let assert Ok(mutated) = mutant.apply(mutant, to: source)

  assert mutated
    == "pub fn add(a: Int, b: Int) -> Int {\n  a - // add the numbers\n    b\n}\n"
}

fn mutant_lines(source: String) -> List(Int) {
  let assert Ok(mutants) =
    mutant.find_mutants(in: SourceFile(
      path: "src/example.gleam",
      content: source,
    ))

  mutants
  |> list.map(fn(mutant) {
    let #(line, _) = mutant.line_column(source, mutant.span.start)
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
  assert mutant.mutate_one(dir, mutant, 3000)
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
    mutant.mutate_one(dir, mutant, 3000)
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

  let assert Ok(outcome) = mutant.mutate_one(root_dir, mutant, 3000)

  let assert Timeout(timed_out_mutant) = outcome
  assert timed_out_mutant == mutant

  let assert Ok(restored) = simplifile.read(source_path)
  assert restored == source
}
