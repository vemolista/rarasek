import gleam/io

@external(erlang, "rarasek_process_ffi", "is_stderr_terminal")
fn is_stderr_terminal() -> Bool

pub opaque type Printer {
  Printer
}

pub fn new() -> Printer {
  Printer
}

/// Prints a result line to stdout.
pub fn println(_printer: Printer, message: String) -> Nil {
  io.println(message)
}

/// Prints a status line to stderr.
pub fn println_error(_printer: Printer, message: String) -> Nil {
  io.println_error(message)
}

/// Rewrites the current progress line on stderr when stderr is a terminal.
pub fn progress(_printer: Printer, message: String) -> Nil {
  case is_stderr_terminal() {
    True -> io.print_error("\r\u{1b}[2K" <> message)
    False -> Nil
  }
}

/// Ends the progress line on stderr, if one was shown.
pub fn finish_progress(_printer: Printer) -> Nil {
  case is_stderr_terminal() {
    True -> io.print_error("\n")
    False -> Nil
  }
}

/// Prints an error line to stderr.
pub fn error(_printer: Printer, message: String) -> Nil {
  io.println_error(message)
}

pub fn with_hidden_cursor(run: fn() -> a) -> a {
  case is_stderr_terminal() {
    True -> {
      io.print_error("\u{1b}[?25l")
      let result = run()
      io.print_error("\u{1b}[?25h")
      result
    }
    False -> run()
  }
}
