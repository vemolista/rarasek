import gleam/io

@external(erlang, "rarasek_process_ffi", "is_stdout_terminal")
fn is_stdout_terminal() -> Bool

pub opaque type Printer {
  Printer
}

pub fn new() -> Printer {
  Printer
}

/// Returns whether stdout is connected to a terminal.
pub fn stdout_is_terminal() -> Bool {
  is_stdout_terminal()
}

/// Prints a result line to stdout.
pub fn println(_printer: Printer, message: String) -> Nil {
  io.println(message)
}

/// Prints a status line to stderr.
pub fn println_error(_printer: Printer, message: String) -> Nil {
  io.println_error(message)
}

/// Prints an error line to stderr.
pub fn error(_printer: Printer, message: String) -> Nil {
  io.println_error(message)
}
