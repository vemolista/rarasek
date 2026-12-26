import gleam/int
import gleam/list
import rarasek/mutant
import rarasek/source_file.{SourceFile}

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
