import gleam/list
import gleam/order
import gleam/result
import gleam/string

/// A compiled glob pattern token.
type Token {
  Literal(String)
  Star
  GlobStar
  Question
  CharacterClass(negated: Bool, ranges: List(#(String, String)))
}

/// Matches `path` against a glob pattern.
///
/// Supported syntax:
///
/// - `*` matches any number of characters except `/`
/// - `**` matches any number of characters including `/`
/// - `?` matches a single character except `/`
/// - `[abc]`, `[a-z]`, and `[!abc]` match a single character in or outside of
///   the given set
///
/// A `**/` matches zero or more directories, so `src/**/*.gleam` matches both
/// `src/main.gleam` and `src/module/main.gleam`.
pub fn matches(pattern: String, path: String) -> Bool {
  let tokens = parse_pattern(normalize(pattern))
  let path = normalize(path)
  match_tokens(tokens, string.to_graphemes(path))
}

fn normalize(path: String) -> String {
  path
  |> string.replace(each: "\\", with: "/")
  |> strip_dot_slash
}

fn strip_dot_slash(path: String) -> String {
  case string.starts_with(path, "./") {
    True -> strip_dot_slash(string.drop_start(from: path, up_to: 2))
    False -> path
  }
}

fn parse_pattern(pattern: String) -> List(Token) {
  parse_tokens(string.to_graphemes(pattern))
}

fn parse_tokens(chars: List(String)) -> List(Token) {
  case chars {
    [] -> []
    ["*", ..rest] -> {
      let #(star_count, rest) = count_stars(rest, 1)
      case star_count > 1 {
        True -> [GlobStar, ..parse_tokens(rest)]
        False -> [Star, ..parse_tokens(rest)]
      }
    }
    ["?", ..rest] -> [Question, ..parse_tokens(rest)]
    ["[", ..rest] ->
      case parse_character_class(rest) {
        Ok(#(token, rest)) -> [token, ..parse_tokens(rest)]
        Error(Nil) -> [Literal("["), ..parse_tokens(rest)]
      }
    [char, ..rest] -> [Literal(char), ..parse_tokens(rest)]
  }
}

fn count_stars(chars: List(String), count: Int) -> #(Int, List(String)) {
  case chars {
    ["*", ..rest] -> count_stars(rest, count + 1)
    _ -> #(count, chars)
  }
}

fn parse_character_class(
  chars: List(String),
) -> Result(#(Token, List(String)), Nil) {
  use #(body, rest) <- result.try(take_until_closing_bracket(chars, []))

  let #(negated, body) = case body {
    ["!", ..rest] | ["^", ..rest] -> #(True, rest)
    _ -> #(False, body)
  }

  case body {
    [] -> Error(Nil)
    _ -> Ok(#(CharacterClass(negated:, ranges: parse_ranges(body)), rest))
  }
}

fn take_until_closing_bracket(
  chars: List(String),
  acc: List(String),
) -> Result(#(List(String), List(String)), Nil) {
  case chars {
    [] -> Error(Nil)
    ["]", ..rest] -> Ok(#(list.reverse(acc), rest))
    [char, ..rest] -> take_until_closing_bracket(rest, [char, ..acc])
  }
}

fn parse_ranges(chars: List(String)) -> List(#(String, String)) {
  case chars {
    [start, "-", end, ..rest] -> [#(start, end), ..parse_ranges(rest)]
    [char, ..rest] -> [#(char, char), ..parse_ranges(rest)]
    [] -> []
  }
}

fn match_tokens(tokens: List(Token), chars: List(String)) -> Bool {
  case tokens, chars {
    [], [] -> True
    [], _ -> False

    [Star, ..rest], _ -> match_star(rest, chars)
    [GlobStar, Literal("/"), ..rest], _ -> match_globstar_slash(rest, chars)
    [GlobStar, ..rest], _ -> match_globstar(rest, chars)

    [Question, ..rest], [char, ..tail] if char != "/" -> match_tokens(rest, tail)

    [Literal(expected), ..rest], [char, ..tail] if char == expected ->
      match_tokens(rest, tail)

    [CharacterClass(negated:, ranges:), ..rest], [char, ..tail] ->
      case char != "/" && class_matches(char, negated, ranges) {
        True -> match_tokens(rest, tail)
        False -> False
      }

    _, _ -> False
  }
}

fn match_star(tokens: List(Token), chars: List(String)) -> Bool {
  case match_tokens(tokens, chars) {
    True -> True
    False ->
      case chars {
        [char, ..rest] if char != "/" -> match_star(tokens, rest)
        _ -> False
      }
  }
}

fn match_globstar(tokens: List(Token), chars: List(String)) -> Bool {
  case match_tokens(tokens, chars) {
    True -> True
    False ->
      case chars {
        [_, ..rest] -> match_globstar(tokens, rest)
        [] -> False
      }
  }
}

fn match_globstar_slash(tokens: List(Token), chars: List(String)) -> Bool {
  case match_tokens(tokens, chars) {
    True -> True
    False ->
      case chars {
        [] -> False
        _ -> skip_directory(tokens, chars)
      }
  }
}

fn skip_directory(tokens: List(Token), chars: List(String)) -> Bool {
  case chars {
    [] -> False
    ["/", ..rest] -> match_globstar_slash(tokens, rest)
    [_, ..rest] -> skip_directory(tokens, rest)
  }
}

fn class_matches(
  char: String,
  negated: Bool,
  ranges: List(#(String, String)),
) -> Bool {
  let matched =
    list.any(ranges, fn(range) {
      let #(start, end) = range
      string.compare(start, char) != order.Gt
      && string.compare(char, end) != order.Gt
    })

  case negated {
    True -> !matched
    False -> matched
  }
}
