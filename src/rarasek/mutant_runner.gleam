import gleam/result
import rarasek/error
import rarasek/mutant.{type Mutant}
import rarasek/process
import simplifile

pub type MutationOutcome {
  // Test failed with this mutant applied.
  Caught(mutant: Mutant)
  // No test failed with this mutant applied.
  Missed(mutant: Mutant)
  // Mutation caused the type check or test suite to run for a long time.
  Timeout(mutant: Mutant)
  // The attempted mutation does not compile.
  Unviable(mutant: Mutant)
}

/// The default time limit for each mutant's test run, in milliseconds.
pub const default_mutation_timeout_ms = 30_000

pub fn mutate_one(
  project_root: String,
  mutant: Mutant,
  timeout_ms: Int,
) -> Result(MutationOutcome, error.RarasekError) {
  let path = mutant.source_file.path
  let original = mutant.source_file.content

  use mutated <- result.try(
    mutant.replace_at(
      original,
      at: mutant.span.start,
      length: mutant.span.end - mutant.span.start,
      with: mutant.replacement(mutant.mutation),
    )
    |> result.map_error(fn(_) {
      let #(line, column) = mutant.line_column(original, mutant.span.start)
      error.CannotApplyMutation(
        path:,
        line:,
        column:,
        mutation: mutant.mutation_to_string(mutant.mutation),
      )
    }),
  )

  case simplifile.write(to: path, contents: mutated) {
    Error(reason) -> {
      // The write might have partially modified the file before failing, so
      // make a best-effort attempt to put the original contents back. Report
      // the write failure as the primary error.
      let _ = restore_source(path, original)
      Error(error.CannotWriteMutatedSource(path:, reason:))
    }
    Ok(_) -> {
      let outcome = run_mutant(project_root, mutant, timeout_ms)

      use _ <- result.try(restore_source(path, original))
      Ok(outcome)
    }
  }
}

fn restore_source(
  path: String,
  original: String,
) -> Result(Nil, error.RarasekError) {
  simplifile.write(to: path, contents: original)
  |> result.map_error(fn(reason) {
    error.CannotRestoreSourceFile(path:, reason:)
  })
}

fn run_mutant(
  project_root: String,
  mutant: Mutant,
  timeout_ms: Int,
) -> MutationOutcome {
  case
    process.run_with_timeout(
      executable: "gleam",
      arguments: ["check"],
      directory: project_root,
      timeout_ms: timeout_ms,
    )
  {
    process.Completed(_) -> {
      case
        process.run_with_timeout(
          executable: "gleam",
          arguments: ["test"],
          directory: project_root,
          timeout_ms: timeout_ms,
        )
      {
        process.Completed(_) -> Missed(mutant)
        process.Failed(_, _) -> Caught(mutant)
        process.TimedOut(_) -> Timeout(mutant)
      }
    }
    process.Failed(_, _) -> Unviable(mutant)
    process.TimedOut(_) -> Timeout(mutant)
  }
}
