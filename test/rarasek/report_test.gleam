import glance
import rarasek/mutant.{Add, IntKind, Mutant, ReplaceBinaryOperator, Subtract}
import rarasek/mutant_runner.{Caught, Missed, Timeout, Unviable}
import rarasek/report
import rarasek/source_file.{SourceFile}

pub fn exit_code_test() {
  let mutant =
    Mutant(
      source_file: SourceFile(
        path: "src/example.gleam",
        content: "pub fn add(a, b) { a + b }",
      ),
      span: glance.Span(23, 24),
      mutation: ReplaceBinaryOperator(from: Add(IntKind), to: Subtract(IntKind)),
    )

  assert report.exit_code_for_outcomes([]) == 0
  assert report.exit_code_for_outcomes([Caught(mutant)]) == 0
  assert report.exit_code_for_outcomes([Unviable(mutant)]) == 0
  assert report.exit_code_for_outcomes([Missed(mutant)]) == 2
  assert report.exit_code_for_outcomes([Timeout(mutant)]) == 2
  assert report.exit_code_for_outcomes([
      Caught(mutant),
      Missed(mutant),
    ])
    == 2
  assert report.exit_code_for_outcomes([
      Caught(mutant),
      Timeout(mutant),
    ])
    == 2
}
