import gleam/io

pub opaque type Printer {
  Printer
}

pub fn new() -> Printer {
  Printer
}

pub fn println(_printer: Printer, message: String) -> Nil {
  io.println(message)
}

pub fn print_rewrite(_printer: Printer, message: String) {
  io.print("\r\u{1b}[2K" <> message)
}

pub fn error(_printer: Printer, message: String) -> Nil {
  io.println_error(message)
}

pub fn with_hidden_cursor(run: fn() -> a) -> a {
  io.print("\u{1b}[?25l")
  let result = run()
  io.print("\u{1b}[?25h")
  result
}
