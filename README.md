 # rarasek

 Rarášek _[ˈraraːʃɛk]_ is a [mutation testing](https://en.wikipedia.org/wiki/Mutation_testing) library for Gleam.

 Mutation testing reveals places in your program where code could be changed without causing any test to fail.

`rarasek` is in currently in development, ready for early testing via [git dependencies](https://gleam.run/documentation/gleam-toml-reference/#Git-dependencies).

## Install

Add `rarasek` to your project as a git dependency:
```toml
# gleam.toml

# ... omitted

[dev_dependencies]
gleeunit = ">= 1.0.0 and < 2.0.0"
rarasek = {
 git = "https://github.com/vemolista/rarasek"
 ref = "aaaaaa" # <--- replace with a recent commit hash
}

```

## Run

From within a Gleam source directory, run
```sh
gleam run -m rarasek
```

An example run could look like:
```sh
❯ gleam run -m rarasek
   Compiled in 0.33s
   Running rarasek.main

source files: 9
mutants identified: 21
caught: 12 missed: 2 unviable: 0 timeout: 0

Mutation results:
    caught: 12
    missed: 2
    unviable: 0
    timed out: 0

Missed mutants:
src/my_project/my_project.gleam:87:22 replace + with /
src/my_project/my_project.gleam:87:22 replace + with *
```

In this case, `rarasek`
1. found 21 mutants (different places your code could be changed),
2. 12 of which were caught (your test suite failed when running again),
3. 2 of which were missed (all tests passed on the mutated code)
4. 0 were unviable (all mutants passed the type checking phase)
5. 0 mutants timed out (tests did not finish within the time limit)

## List mutants

Discover mutants without running tests or copying the project:

```sh
gleam run -m rarasek -- --list
```

This prints one discovered mutant per line:

```
src/my_project/my_project.gleam:87:22 replace + with -
src/my_project/my_project.gleam:87:22 replace + with *
src/my_project/my_project.gleam:87:22 replace + with /
```

## Only mutate specific files

Use `--file` with comma-separated glob patterns to limit mutant discovery:

```sh
gleam run -m rarasek -- --file=src/foo.gleam,src/generated/**/*.gleam
```

Patterns are matched against paths relative to the project root (for example `src/foo.gleam`) and relative to `src/` (for example `foo.gleam`). `*`, `**`, `?`, and character classes like `[a-z]` are supported. File selection also applies to `--list`.

## Exit codes

- `0`: no mutants were missed or timed out.
- `1`: `rarasek` could not run (invalid arguments, project setup errors, source parse errors, baseline tests failing).
- `2`: at least one mutant was missed or timed out.

The mutation report is written to stdout. Progress, status and error messages are written to stderr.

## Configuration

Options are read from your project's `gleam.toml` under `[tool.rarasek]`:

```toml
[tool.rarasek]
timeout_seconds = 10
exclude_globs = ["src/generated/**"]
also_copy = ["fixtures", "priv/data.json"]
```

- `timeout_seconds`: Maximum time in seconds for each baseline test, check, and mutant test run (default: 30). The `--timeout` CLI flag takes precedence.
- `exclude_globs`: List of glob patterns for files that should not be mutated (default: none). Patterns are matched against paths relative to the project root (for example `src/generated/**`) and relative to `src/` (for example `generated/**`). `*`, `**`, `?`, and character classes like `[a-z]` are supported. Excluded files are still compiled and tested, but no mutants are generated for them.
- `also_copy`: List of files or directories, relative to the project root, to copy into `.rarasek` alongside `src/` and `test/` (default: none). Paths are copied after `src/` and `test/`. This is useful when your tests read fixture files using relative paths.

## Ignoring functions

To skip a function from mutation, place a `// rarasek: ignore` comment at the start of a line before the function:

```gleam
// rarasek: ignore covered by integration tests
pub fn parse_wire_format(input: BitArray) -> Result(Message, Error) {
  // ...
}
```

The directive applies to the next function in the file. Any text after the keyword is treated as a free-form reason and ignored by rarasek. Indented comments, such as comments inside a function body, are not treated as directives.

Ignored functions are still compiled and tested, but no mutants are generated for them. The directive is also respected by `--list`.

## Limitations

**Only binary operations are mutated**

The only mutations currently implemented are arithmetic and binary operator replacements, like substituting `+` with `-`. More mutation types will be implemented in the future, potentially revealing more missed mutants.

**Timeout**

The baseline test run, each mutant's type check, and each mutant's test run are limited to 30 seconds by default. Runs that do not finish in time are killed; mutants whose checks or tests time out are reported as timed out, while a baseline timeout aborts the run with an error. See [Configuration](#configuration) for changing the limit.

## What's rarášek?

In Czech, rarášek is a little demon or imp, generally wreaking havoc and causing mischief wherever it goes.

I chose because 1) mutation testing is all about causing havoc and seeing what pops up, 2) it's a cute Czech word, 3) when this library takes over the world I derive immense enjoyment from watching everyone squirm when pronouncing "rarášek" 😈.

## Acknowledgements

I took inspiration from other mutation libraries, mainly [cargo-mutants](https://github.com/sourcefrog/cargo-mutants). Thank you for your work folks!

## License

MIT.
