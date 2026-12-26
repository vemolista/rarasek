import rarasek/version
import simplifile
import tom

/// Guards against `version.gleam` drifting from `gleam.toml`.
pub fn version_matches_gleam_toml_test() {
  let assert Ok(source) = simplifile.read("gleam.toml")
  let assert Ok(document) = tom.parse(source)
  let assert Ok(declared) = tom.get_string(document, ["version"])
  assert version.version == declared
}
