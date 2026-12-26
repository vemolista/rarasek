import gleam/int
import gleam/list
import gleam/string
import rarasek/mutant
import rarasek/mutant_runner.{
  type MutationOutcome, Caught, Missed, Timeout, Unviable,
}

pub fn outcome_line(outcome: MutationOutcome) -> String {
  case outcome {
    Caught(mutant: m) -> "caught " <> mutant.describe(m)
    Missed(mutant: m) -> "missed " <> mutant.describe(m)
    Unviable(mutant: m) -> "unviable " <> mutant.describe(m)
    Timeout(mutant: m) -> "timeout " <> mutant.describe(m)
  }
}

/// Returns the process exit code for a mutation run.
///
/// `2` when any mutant was missed or timed out, `0` otherwise.
pub fn exit_code_for_outcomes(outcomes: List(MutationOutcome)) -> Int {
  case
    list.any(outcomes, fn(outcome) {
      case outcome {
        Missed(_) | Timeout(_) -> True
        Caught(_) | Unviable(_) -> False
      }
    })
  {
    True -> 2
    False -> 0
  }
}

pub fn report(outcomes: List(MutationOutcome)) -> String {
  "Mutation results:\n"
  <> "    caught: "
  <> list.count(outcomes, fn(outcome) { outcome == Caught(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> "    missed: "
  <> list.count(outcomes, fn(outcome) { outcome == Missed(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> "    unviable: "
  <> list.count(outcomes, fn(outcome) { outcome == Unviable(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> "    timed out: "
  <> list.count(outcomes, fn(outcome) { outcome == Timeout(outcome.mutant) })
  |> int.to_string
  <> "\n"
  <> {
    case
      list.count(outcomes, fn(outcome) { outcome == Missed(outcome.mutant) })
    {
      0 -> ""
      _ ->
        "Missed mutants:\n"
        <> list.filter(outcomes, fn(outcome) {
          outcome == Missed(outcome.mutant)
        })
        |> list.map(with: fn(outcome) { mutant.describe(outcome.mutant) })
        |> string.join(with: "\n")
    }
  }
}
