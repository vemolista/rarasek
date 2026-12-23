pub type CommandResult {
  Completed(output: String)
  Failed(code: Int, output: String)
  TimedOut(output: String)
}

/// Runs an external command, killing its process tree and returning
/// `TimedOut` if it does not finish within `timeout_ms`.
@external(erlang, "rarasek_process_ffi", "run_with_timeout")
pub fn run_with_timeout(
  executable executable: String,
  arguments arguments: List(String),
  directory directory: String,
  timeout_ms timeout_ms: Int,
) -> CommandResult
