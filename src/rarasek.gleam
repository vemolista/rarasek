// Build a list of mutations
//
// Make a copy of the source
//
// For each mutation:
//   apply the mutation by patching the file
//   run gleam check to check the viability of the mutant
//   run gleam test, save output to log
//   if test succeeded:
//     test coverage is insufficient, or mutation was a no-op
//   revert mutation
//
// Report results

import argv
import filepath
import glance
import gleam/bit_array
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import glint
import shellout
import simplifile

pub fn main() -> Nil {
  let args = argv.load().arguments

  let cli =
    glint.new()
    |> glint.as_module
    |> glint.with_name("rarasek")
    |> glint.pretty_help(glint.default_pretty_help())
    |> glint.add(at: [], do: command_rarasek())

  glint.run(cli, args)
}

fn command_rarasek() -> glint.Command(Nil) {
  use <- glint.command_help("Runs mutation testing")

  use _, _, _ <- glint.command()

  let res = {
    // TODO: do not assume running from root
    use _ <- result.try(copy_project(".") |> result.map_error(fn(_) { todo }))
    use files <- result.try(
      gather_gleam_files("./.rarasek") |> result.map_error(fn(_) { todo }),
    )

    let mutants =
      list.fold(over: files, from: [], with: fn(acc, file) {
        let assert Ok(content) = simplifile.read(file)
        let mutants = find_mutants(in: SourceFile(file, content))
        list.prepend(acc, mutants)
      })
      |> list.flatten

    let outcomes = mutate("./.rarasek", mutants)

    Ok(report(outcomes))
  }

  case res {
    Ok(v) -> io.println(v)
    Error(_) -> todo
  }
}

pub fn replace_at(
  source: String,
  at offset: Int,
  length length: Int,
  with replacement: String,
) -> Result(String, Nil) {
  case <<source:utf8>> {
    <<prefix:bytes-size(offset), _:bytes-size(length), rest:bits>> -> {
      bit_array.to_string(<<prefix:bits, replacement:utf8, rest:bits>>)
    }
    _ -> Error(Nil)
  }
}

/// Given a root directory, returns a list of all gleam files in
/// children directories
pub fn gather_gleam_files(root_directory: String) -> Result(List(String), Nil) {
  case simplifile.get_files(in: root_directory) {
    Ok(files) -> {
      let gleam_files =
        list.filter(files, keeping: fn(file) {
          case filepath.extension(file) {
            Ok(extension) -> extension == "gleam"
            Error(_) -> False
          }
        })

      Ok(gleam_files)
    }
    Error(_) -> Error(Nil)
  }
}

pub fn copy_project(root_directory: String) {
  let target_dir = root_directory <> "/.rarasek"
  let _ = simplifile.create_directory(target_dir)

  let _ =
    simplifile.copy_directory(
      at: root_directory <> "/src",
      to: target_dir <> "/src",
    )
  let _ =
    simplifile.copy_directory(
      at: root_directory <> "/test",
      to: target_dir <> "/test",
    )
  let _ =
    simplifile.copy_file(
      at: root_directory <> "/gleam.toml",
      to: target_dir <> "/gleam.toml",
    )
  let _ =
    simplifile.copy_file(
      at: root_directory <> "/manifest.toml",
      to: target_dir <> "/manifest.toml",
    )
}

pub type Mutant {
  Mutant(source_file: SourceFile, span: glance.Span, mutation: Mutation)
}

pub type SourceFile {
  SourceFile(path: String, content: String)
}

pub type Mutation {
  ReplaceBinaryOperator(from: BinaryOperator, to: BinaryOperator)
}

pub type BinaryOperator {
  Add(NumberKind)
  Subtract(NumberKind)
}

pub type NumberKind {
  IntKind
  FloatKind
}

pub fn replacement(mutation: Mutation) -> String {
  case mutation {
    ReplaceBinaryOperator(_, to) -> binary_operator_to_string(to)
  }
}

fn binary_operator_to_string(operator: BinaryOperator) -> String {
  case operator {
    Add(IntKind) -> "+"
    Add(FloatKind) -> "+."

    Subtract(IntKind) -> "-"
    Subtract(FloatKind) -> "-."
  }
}

pub fn apply(mutant: Mutant, to source: String) {
  replace_at(
    source,
    at: mutant.span.start,
    length: mutant.span.end - mutant.span.start,
    with: replacement(mutant.mutation),
  )
}

fn do_find_binary_operators(source_file, acc, fs) {
  case fs {
    [] -> acc
    [func, ..rest] -> {
      do_find_binary_operators(
        source_file,
        list.prepend(acc, find_bin_op_in_statement(source_file, func)),
        rest,
      )
    }
  }
}

pub fn find_mutants(in source: SourceFile) -> List(Mutant) {
  let assert Ok(parsed) = glance.module(source.content)

  let functions = parsed.functions

  case functions {
    [] -> []
    fns ->
      do_find_binary_operators(
        source,
        [],
        list.map(fns, fn(f) { f.definition.body }) |> list.flatten,
      )
  }
  |> list.flatten
}

fn find_bin_op_in_statement(
  source_file: SourceFile,
  statement: glance.Statement,
) -> List(Mutant) {
  case statement {
    glance.Use(_, _, _) -> []
    glance.Assignment(_, _, _, _, _) -> []
    glance.Assert(_, _, _) -> []
    glance.Expression(expression) -> {
      find_bin_op_in_expression(source_file, expression)
    }
  }
}

fn find_bin_op_in_expression(
  source_file: SourceFile,
  expression: glance.Expression,
) -> List(Mutant) {
  case expression {
    glance.NegateInt(location: _, value:) ->
      find_bin_op_in_expression(source_file, value)
    glance.NegateBool(location: _, value:) ->
      find_bin_op_in_expression(source_file, value)
    glance.Block(location: _, statements:) -> {
      list.fold(statements, from: [], with: fn(acc, statement) {
        list.prepend(acc, find_bin_op_in_statement(source_file, statement))
      })
      |> list.flatten
    }
    glance.BinaryOperator(location: _, name:, left:, right:) -> {
      case name {
        glance.AddInt | glance.AddFloat | glance.SubFloat | glance.SubInt -> {
          let operator = binary_operator_from_glance(name)
          // TODO: i think this is not tail recursive
          let left_mutants = find_bin_op_in_expression(source_file, left)
          let right_mutants = find_bin_op_in_expression(source_file, right)

          binary_replacements(operator)
          |> list.map(fn(replacement) {
            Mutant(
              source_file:,
              // TODO: the span should be calculated without comments and
              // whitespace to prevent changing irrelevant text, although it's
              // probably not harmful either
              span: glance.Span(left.location.end, right.location.start),
              mutation: ReplaceBinaryOperator(from: operator, to: replacement),
            )
          })
          // TODO: the performance of this is probably absolute poop
          |> list.append(left_mutants)
          |> list.append(right_mutants)
        }
        _ -> []
      }
    }
    glance.Echo(location: _, expression:, message: _) ->
      case expression {
        Some(v) -> find_bin_op_in_expression(source_file, v)
        None -> []
      }
    _ -> []
  }
}

fn binary_replacements(operator: BinaryOperator) -> List(BinaryOperator) {
  case operator {
    Add(kind) -> [Subtract(kind)]
    Subtract(kind) -> [Add(kind)]
  }
}

fn binary_operator_from_glance(
  operator: glance.BinaryOperator,
) -> BinaryOperator {
  case operator {
    glance.AddInt -> Add(IntKind)
    glance.AddFloat -> Add(FloatKind)
    glance.SubInt -> Subtract(IntKind)
    glance.SubFloat -> Subtract(FloatKind)
    v ->
      panic as { "bin operator for " <> string.inspect(v) <> " not implemented" }
  }
}

pub fn mutate(
  project_root: String,
  mutants: List(Mutant),
) -> List(MutationOutcome) {
  list.fold(over: mutants, from: [], with: fn(acc, mutant) {
    let outcome = mutate_one(project_root, mutant)
    list.prepend(acc, outcome)
  })
}

pub type MutationOutcome {
  // Test failed with this mutant applied.
  Caught(mutant: Mutant)
  // No test failed with this mutant applied.
  Missed(mutant: Mutant)
  // Mutation caused the test suite to run for a long time.
  Timeout(mutant: Mutant)
  // The attempted mutation does not compile.
  Unviable(mutant: Mutant)
}

pub fn mutate_one(project_root: String, mutant: Mutant) -> MutationOutcome {
  let assert Ok(mutated) =
    replace_at(
      mutant.source_file.content,
      at: mutant.span.start,
      length: mutant.span.end - mutant.span.start,
      with: replacement(mutant.mutation),
    )

  let assert Ok(_) =
    simplifile.write(to: mutant.source_file.path, contents: mutated)

  let outcome = case
    shellout.command("gleam", with: ["check"], in: project_root, opt: [])
  {
    Error(_) -> Unviable(mutant)
    Ok(_) -> {
      case
        shellout.command("gleam", with: ["test"], in: project_root, opt: [])
      {
        Ok(v) -> {
          echo v
          Missed(mutant)
        }
        Error(v) -> {
          echo v
          Caught(mutant)
        }
      }
    }
  }

  let assert Ok(_) =
    simplifile.write(
      to: mutant.source_file.path,
      contents: mutant.source_file.content,
    )

  outcome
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
}
