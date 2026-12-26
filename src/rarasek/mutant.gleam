import glance
import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import rarasek/error
import rarasek/process
import simplifile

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
  Multiply(NumberKind)
  Divide(NumberKind)
  LessThan(NumberKind)
  LessThanOrEqual(NumberKind)
  GreaterThan(NumberKind)
  GreaterThanOrEqual(NumberKind)
  And
  Or
  Equal
  NotEqual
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

    Multiply(IntKind) -> "*"
    Multiply(FloatKind) -> "*."

    Divide(IntKind) -> "/"
    Divide(FloatKind) -> "/."

    LessThan(IntKind) -> "<"
    LessThan(FloatKind) -> "<."

    LessThanOrEqual(IntKind) -> "<="
    LessThanOrEqual(FloatKind) -> "<=."

    GreaterThan(IntKind) -> ">"
    GreaterThan(FloatKind) -> ">."

    GreaterThanOrEqual(IntKind) -> ">="
    GreaterThanOrEqual(FloatKind) -> ">=."

    And -> "&&"
    Or -> "||"
    Equal -> "=="
    NotEqual -> "!="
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

pub fn find_mutants(
  in source: SourceFile,
) -> Result(List(Mutant), glance.Error) {
  use parsed <- result.try(glance.module(source.content))

  let ignored_offsets =
    ignored_function_offsets(source.content, parsed.functions)

  let statements =
    parsed.functions
    |> list.filter(fn(function) {
      !list.contains(ignored_offsets, function.definition.location.start)
    })
    |> list.map(fn(function) { function.definition.body })
    |> list.flatten

  Ok(find_mutants_in_statements(source, statements))
}

const ignore_directive = "// rarasek: ignore"

fn ignored_function_offsets(
  source: String,
  functions: List(glance.Definition(glance.Function)),
) -> List(Int) {
  let function_starts =
    functions
    |> list.map(fn(function) {
      let #(line, _) = line_column(source, function.definition.location.start)
      #(line, function.definition.location.start)
    })
    |> list.sort(fn(a, b) { int.compare(a.0, b.0) })

  source
  |> ignore_directive_lines()
  |> list.filter_map(fn(directive_line) {
    function_starts
    |> list.find(fn(function) { function.0 > directive_line })
    |> result.map(fn(function) { function.1 })
  })
  |> list.unique
}

fn ignore_directive_lines(source: String) -> List(Int) {
  source
  |> string.split(on: "\n")
  |> list.index_map(fn(line, index) { #(index + 1, line) })
  |> list.filter(fn(entry) { is_ignore_directive(entry.1) })
  |> list.map(fn(entry) { entry.0 })
}

fn is_ignore_directive(line: String) -> Bool {
  case string.starts_with(line, ignore_directive) {
    False -> False
    True -> {
      let rest =
        string.drop_start(from: line, up_to: string.length(ignore_directive))

      rest == ""
      || string.starts_with(rest, " ")
      || string.starts_with(rest, "\t")
      || string.starts_with(rest, "\r")
    }
  }
}

fn find_mutants_in_statements(
  source_file: SourceFile,
  statements: List(glance.Statement),
) -> List(Mutant) {
  list.flat_map(statements, with: fn(statement) {
    find_mutants_in_statement(source_file, statement)
  })
}

fn find_mutants_in_statement(
  source_file: SourceFile,
  statement: glance.Statement,
) -> List(Mutant) {
  case statement {
    glance.Use(_, _, func) -> find_mutants_in_expression(source_file, func)
    glance.Assignment(_, _, _, _, expression) ->
      find_mutants_in_expression(source_file, expression)
    glance.Assert(_, _, _) -> []
    glance.Expression(expression) -> {
      find_mutants_in_expression(source_file, expression)
    }
  }
}

fn find_mutants_in_expression(
  source_file: SourceFile,
  expression: glance.Expression,
) -> List(Mutant) {
  case expression {
    glance.NegateInt(value:, ..) | glance.NegateBool(value:, ..) ->
      find_mutants_in_expression(source_file, value)

    glance.Block(statements:, ..) ->
      find_mutants_in_statements(source_file, statements)

    glance.BinaryOperator(name:, left:, right:, ..) ->
      find_mutants_in_binary_operator(source_file, name, left, right)

    glance.Echo(expression:, message:, ..) ->
      list.append(
        find_mutants_in_optional_expression(source_file, expression),
        find_mutants_in_optional_expression(source_file, message),
      )

    glance.Tuple(elements:, ..) ->
      find_mutants_in_expressions(source_file, elements)

    glance.List(elements:, rest:, ..) ->
      list.append(
        find_mutants_in_expressions(source_file, elements),
        find_mutants_in_optional_expression(source_file, rest),
      )

    glance.Fn(body:, ..) -> find_mutants_in_statements(source_file, body)

    glance.RecordUpdate(record:, fields:, ..) ->
      list.append(
        find_mutants_in_expression(source_file, record),
        find_mutants_in_record_update_fields(source_file, fields),
      )

    glance.FieldAccess(container:, ..) ->
      find_mutants_in_expression(source_file, container)

    glance.Call(function:, arguments:, ..) ->
      find_mutants_in_application(source_file, function, arguments)

    glance.FnCapture(function:, arguments_before:, arguments_after:, ..) ->
      find_mutants_in_application(
        source_file,
        function,
        list.append(arguments_before, arguments_after),
      )

    glance.TupleIndex(tuple:, ..) ->
      find_mutants_in_expression(source_file, tuple)

    glance.BitString(segments:, ..) ->
      find_mutants_in_bit_string_segments(source_file, segments)

    glance.Case(subjects:, clauses:, ..) ->
      list.append(
        find_mutants_in_expressions(source_file, subjects),
        find_mutants_in_clauses(source_file, clauses),
      )

    glance.Panic(message:, ..) | glance.Todo(message:, ..) ->
      find_mutants_in_optional_expression(source_file, message)

    glance.Int(..)
    | glance.Float(..)
    | glance.String(..)
    | glance.Variable(..) -> []
  }
}

fn find_mutants_in_expressions(
  source_file: SourceFile,
  expressions: List(glance.Expression),
) -> List(Mutant) {
  list.flat_map(expressions, with: fn(expression) {
    find_mutants_in_expression(source_file, expression)
  })
}

fn find_mutants_in_optional_expression(
  source_file: SourceFile,
  expression: Option(glance.Expression),
) -> List(Mutant) {
  case expression {
    Some(expression) -> find_mutants_in_expression(source_file, expression)
    None -> []
  }
}

fn find_mutants_in_fields(
  source_file: SourceFile,
  fields: List(glance.Field(glance.Expression)),
) -> List(Mutant) {
  list.flat_map(fields, with: fn(field) {
    case field {
      glance.LabelledField(item:, ..) ->
        find_mutants_in_expression(source_file, item)
      glance.ShorthandField(..) -> []
      glance.UnlabelledField(item:) ->
        find_mutants_in_expression(source_file, item)
    }
  })
}

fn find_mutants_in_application(
  source_file: SourceFile,
  function: glance.Expression,
  arguments: List(glance.Field(glance.Expression)),
) -> List(Mutant) {
  list.append(
    find_mutants_in_expression(source_file, function),
    find_mutants_in_fields(source_file, arguments),
  )
}

fn find_mutants_in_record_update_fields(
  source_file: SourceFile,
  fields: List(glance.RecordUpdateField(glance.Expression)),
) -> List(Mutant) {
  list.flat_map(fields, with: fn(field) {
    case field {
      glance.RecordUpdateField(item:, ..) ->
        find_mutants_in_optional_expression(source_file, item)
    }
  })
}

fn find_mutants_in_clauses(
  source_file: SourceFile,
  clauses: List(glance.Clause),
) -> List(Mutant) {
  list.flat_map(clauses, with: fn(clause) {
    case clause {
      glance.Clause(guard:, body:, ..) ->
        list.append(
          find_mutants_in_optional_expression(source_file, guard),
          find_mutants_in_expression(source_file, body),
        )
    }
  })
}

fn find_mutants_in_bit_string_segments(
  source_file: SourceFile,
  segments: List(
    #(glance.Expression, List(glance.BitStringSegmentOption(glance.Expression))),
  ),
) -> List(Mutant) {
  list.flat_map(segments, with: fn(segment) {
    let #(expression, options) = segment

    list.append(
      find_mutants_in_expression(source_file, expression),
      find_mutants_in_bit_string_options(source_file, options),
    )
  })
}

fn find_mutants_in_bit_string_options(
  source_file: SourceFile,
  options: List(glance.BitStringSegmentOption(glance.Expression)),
) -> List(Mutant) {
  list.flat_map(options, with: fn(option) {
    case option {
      glance.SizeValueOption(expression) ->
        find_mutants_in_expression(source_file, expression)
      _ -> []
    }
  })
}

fn find_mutants_in_binary_operator(
  source_file: SourceFile,
  name: glance.BinaryOperator,
  left: glance.Expression,
  right: glance.Expression,
) -> List(Mutant) {
  let operand_mutants =
    list.append(
      find_mutants_in_expression(source_file, left),
      find_mutants_in_expression(source_file, right),
    )

  case binary_operator_from_glance(name) {
    Error(_) -> operand_mutants
    Ok(operator) -> {
      case
        binary_operator_span(
          source_file.content,
          left.location,
          right.location,
          binary_operator_to_string(operator),
        )
      {
        Error(_) -> operand_mutants
        Ok(span) -> {
          let operator_mutants =
            binary_replacements(operator)
            |> list.map(fn(replacement) {
              Mutant(
                source_file:,
                span:,
                mutation: ReplaceBinaryOperator(from: operator, to: replacement),
              )
            })

          list.append(operator_mutants, operand_mutants)
        }
      }
    }
  }
}

fn binary_operator_span(
  source: String,
  left: glance.Span,
  right: glance.Span,
  operator: String,
) -> Result(glance.Span, Nil) {
  let start = left.end
  let length = right.start - start
  let between = case <<source:utf8>> {
    <<_:bytes-size(start), between:bytes-size(length), _:bits>> ->
      bit_array.to_string(between)
    _ -> Error(Nil)
  }

  use between <- result.try(between)
  let stripped = strip_whitespace_and_comments(between)

  case string.starts_with(stripped, operator) {
    True -> {
      let operator_start =
        left.end
        + { bit_array.from_string(between) |> bit_array.byte_size }
        - { bit_array.from_string(stripped) |> bit_array.byte_size }
      Ok(glance.Span(
        operator_start,
        operator_start
          + { bit_array.from_string(operator) |> bit_array.byte_size },
      ))
    }
    False -> Error(Nil)
  }
}

fn strip_whitespace_and_comments(source: String) -> String {
  let stripped = string.trim_start(source)

  case string.starts_with(stripped, "//") {
    True ->
      case string.split_once(stripped, on: "\n") {
        Ok(#(_, rest)) -> strip_whitespace_and_comments(rest)
        Error(_) -> ""
      }
    False -> stripped
  }
}

fn binary_replacements(operator: BinaryOperator) -> List(BinaryOperator) {
  case operator {
    Add(kind) -> [Subtract(kind), Multiply(kind), Divide(kind)]
    Subtract(kind) -> [Add(kind), Multiply(kind), Divide(kind)]
    Multiply(kind) -> [Add(kind), Divide(kind), Subtract(kind)]
    Divide(kind) -> [Add(kind), Subtract(kind), Multiply(kind)]
    LessThan(kind) -> [
      LessThanOrEqual(kind),
      GreaterThan(kind),
      GreaterThanOrEqual(kind),
    ]
    LessThanOrEqual(kind) -> [
      LessThan(kind),
      GreaterThan(kind),
      GreaterThanOrEqual(kind),
    ]
    GreaterThan(kind) -> [
      LessThan(kind),
      LessThanOrEqual(kind),
      GreaterThanOrEqual(kind),
    ]
    GreaterThanOrEqual(kind) -> [
      LessThan(kind),
      LessThanOrEqual(kind),
      GreaterThan(kind),
    ]
    And -> [Or]
    Or -> [And]
    Equal -> [NotEqual]
    NotEqual -> [Equal]
  }
}

fn binary_operator_from_glance(
  operator: glance.BinaryOperator,
) -> Result(BinaryOperator, Nil) {
  case operator {
    glance.AddInt -> Ok(Add(IntKind))
    glance.AddFloat -> Ok(Add(FloatKind))

    glance.SubInt -> Ok(Subtract(IntKind))
    glance.SubFloat -> Ok(Subtract(FloatKind))

    glance.MultInt -> Ok(Multiply(IntKind))
    glance.MultFloat -> Ok(Multiply(FloatKind))

    glance.DivInt -> Ok(Divide(IntKind))
    glance.DivFloat -> Ok(Divide(FloatKind))

    glance.LtInt -> Ok(LessThan(IntKind))
    glance.LtFloat -> Ok(LessThan(FloatKind))

    glance.LtEqInt -> Ok(LessThanOrEqual(IntKind))
    glance.LtEqFloat -> Ok(LessThanOrEqual(FloatKind))

    glance.GtInt -> Ok(GreaterThan(IntKind))
    glance.GtFloat -> Ok(GreaterThan(FloatKind))

    glance.GtEqInt -> Ok(GreaterThanOrEqual(IntKind))
    glance.GtEqFloat -> Ok(GreaterThanOrEqual(FloatKind))

    glance.And -> Ok(And)
    glance.Or -> Ok(Or)
    glance.Eq -> Ok(Equal)
    glance.NotEq -> Ok(NotEqual)

    glance.RemainderInt | glance.Pipe | glance.Concatenate -> Error(Nil)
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
    replace_at(
      original,
      at: mutant.span.start,
      length: mutant.span.end - mutant.span.start,
      with: replacement(mutant.mutation),
    )
    |> result.map_error(fn(_) {
      let #(line, column) = line_column(original, mutant.span.start)
      error.CannotApplyMutation(
        path:,
        line:,
        column:,
        mutation: mutation_to_string(mutant.mutation),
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

pub fn describe(mutant: Mutant) -> String {
  let #(line, column) =
    line_column(mutant.source_file.content, mutant.span.start)

  relative_to_src(mutant.source_file.path)
  <> ":"
  <> int.to_string(line)
  <> ":"
  <> int.to_string(column)
  <> " "
  <> mutation_to_string(mutant.mutation)
}

fn relative_to_src(path: String) -> String {
  let parts = string.split(path, on: "/src/")
  case parts {
    [_, ..] -> "src/" <> result.unwrap(list.last(parts), or: "")
    _ -> path
  }
}

fn mutation_to_string(mutation: Mutation) -> String {
  case mutation {
    ReplaceBinaryOperator(from:, to:) ->
      "replace "
      <> binary_operator_to_string(from)
      <> " with "
      <> binary_operator_to_string(to)
  }
}

pub fn line_column(source: String, offset: Int) -> #(Int, Int) {
  // Lines are split on "\n"; each split line loses its newline byte.
  find_line(string.split(source, on: "\n"), offset, 0, 1)
}

fn find_line(
  lines: List(String),
  offset: Int,
  line_start: Int,
  line: Int,
) -> #(Int, Int) {
  case lines {
    [] -> #(line, 1)
    [text, ..rest] -> {
      let line_end =
        line_start + { bit_array.from_string(text) |> bit_array.byte_size }
      case offset <= line_end {
        True -> #(line, column_in_line(text, offset - line_start) + 1)
        False -> find_line(rest, offset, line_end + 1, line + 1)
      }
    }
  }
}

fn column_in_line(line: String, byte_offset: Int) -> Int {
  let #(_, column) =
    line
    |> string.to_graphemes
    |> list.fold(#(0, 0), fn(acc, grapheme) {
      let #(bytes, column) = acc
      case bytes < byte_offset {
        True -> #(
          bytes + { bit_array.from_string(grapheme) |> bit_array.byte_size },
          column + 1,
        )
        False -> acc
      }
    })

  column
}
