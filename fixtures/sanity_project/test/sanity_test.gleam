import gleeunit
import sanity

pub fn main() -> Nil {
  gleeunit.main()
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  assert sanity.main() == 2
}
