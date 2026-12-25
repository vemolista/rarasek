import rarasek/glob

pub fn glob_matches_test() {
  assert glob.matches("src/main.gleam", "src/main.gleam")
  assert !glob.matches("src/main.gleam", "src/other.gleam")

  assert glob.matches("src/*.gleam", "src/main.gleam")
  assert !glob.matches("src/*.gleam", "src/nested/main.gleam")

  assert glob.matches("src/**/*.gleam", "src/main.gleam")
  assert glob.matches("src/**/*.gleam", "src/nested/main.gleam")
  assert glob.matches("src/**/*.gleam", "src/a/b/main.gleam")
  assert !glob.matches("src/**/*.gleam", "test/main.gleam")

  assert glob.matches("**/main.gleam", "main.gleam")
  assert glob.matches("**/main.gleam", "src/nested/main.gleam")
  assert !glob.matches("**/main.gleam", "src/nested/remain.gleam")

  assert glob.matches("src/mod?.gleam", "src/mod1.gleam")
  assert !glob.matches("src/mod?.gleam", "src/mod12.gleam")

  assert glob.matches("src/[ab].gleam", "src/a.gleam")
  assert !glob.matches("src/[ab].gleam", "src/c.gleam")
  assert glob.matches("src/[!ab].gleam", "src/c.gleam")
  assert !glob.matches("src/[!ab].gleam", "src/a.gleam")
  assert glob.matches("src/[a-z].gleam", "src/m.gleam")

  assert glob.matches("src/*.gleam", "./src/main.gleam")
  assert glob.matches("src\\*.gleam", "src/main.gleam")
}
