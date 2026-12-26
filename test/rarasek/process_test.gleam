import envoy
import filepath
import gleam/int
import gleam/list
import gleam/string
import gleam/time/duration
import gleam/time/timestamp
import rarasek/process
import shellout
import simplifile
import temporary

pub fn process_success_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let result =
        process.run_with_timeout(
          executable: "/bin/sh",
          arguments: ["-c", "printf 'hello\\n'"],
          directory: dir,
          timeout_ms: 10_000,
        )

      assert result == process.Completed("hello\n")
    }
  }
}

pub fn process_nonzero_exit_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let result =
        process.run_with_timeout(
          executable: "/bin/sh",
          arguments: ["-c", "printf 'oops\\n'; exit 7"],
          directory: dir,
          timeout_ms: 10_000,
        )

      let assert process.Failed(code, output) = result
      assert code == 7
      assert output == "oops\n"
    }
  }
}

pub fn process_missing_executable_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let result =
        process.run_with_timeout(
          executable: "rarasek_command_that_does_not_exist_12345",
          arguments: [],
          directory: dir,
          timeout_ms: 1000,
        )

      let assert process.Failed(code, output) = result
      assert code == 1
      assert string.contains(output, "not found")
    }
  }
}

pub fn process_timeout_and_output_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let start = timestamp.system_time()
      let result =
        process.run_with_timeout(
          executable: "/bin/sh",
          arguments: ["-c", "printf 'ready\\n'; sleep 30"],
          directory: dir,
          timeout_ms: 750,
        )
      let elapsed = elapsed_ms(start)

      let assert process.TimedOut(output) = result
      assert string.contains(output, "ready")
      assert elapsed >= 375
      assert elapsed < 5000
    }
  }
}

pub fn process_timeout_is_total_not_idle_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let script =
        "i=0; while [ \"$i\" -lt 30 ]; do echo tick; sleep 0.1; i=$((i + 1)); done"
      let start = timestamp.system_time()
      let result =
        process.run_with_timeout(
          executable: "/bin/sh",
          arguments: ["-c", script],
          directory: dir,
          timeout_ms: 500,
        )
      let elapsed = elapsed_ms(start)

      let assert process.TimedOut(_) = result
      assert elapsed < 2000
    }
  }
}

pub fn process_timeout_kills_descendants_but_not_bystander_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let bystander = start_bystander(dir)
      assert pid_alive(bystander)

      let script =
        "echo $$ > \"$1/root.pid\"; "
        <> "sleep 30 & child=$!; "
        <> "echo \"$child\" > \"$1/child.pid\"; "
        <> "ps -A -o pid=,pgid= | awk -v p=$$ '$1 == p { print $2 }' > \"$1/root.pgid\"; "
        <> "ps -A -o pid=,pgid= | awk -v p=$child '$1 == p { print $2 }' > \"$1/child.pgid\"; "
        <> "wait"

      let result =
        process.run_with_timeout(
          executable: "/bin/sh",
          arguments: ["-c", script, "sh", dir],
          directory: dir,
          timeout_ms: 1200,
        )

      let assert process.TimedOut(_) = result

      let root_pid = read_pid_file(filepath.join(dir, "root.pid"))
      let child_pid = read_pid_file(filepath.join(dir, "child.pid"))
      let root_pgid = read_pid_file(filepath.join(dir, "root.pgid"))
      let child_pgid = read_pid_file(filepath.join(dir, "child.pgid"))

      assert root_pgid == root_pid
      assert child_pgid == root_pid
      assert wait_pid_dead(root_pid, dir)
      assert wait_pid_dead(child_pid, dir)
      assert pid_alive(bystander)

      kill_pid(bystander)
    }
  }
}

pub fn process_timeout_escalates_after_ignored_term_test() {
  case is_windows() {
    True -> Ok(Nil)
    False -> {
      use dir <- temporary.create(temporary.directory())

      let script =
        "echo $$ > \"$1/root.pid\"; trap '' TERM; while true; do sleep 1; done"
      let start = timestamp.system_time()
      let result =
        process.run_with_timeout(
          executable: "/bin/sh",
          arguments: ["-c", script, "sh", dir],
          directory: dir,
          timeout_ms: 800,
        )
      let elapsed = elapsed_ms(start)

      let assert process.TimedOut(output) = result
      assert output == ""
      let root_pid = read_pid_file(filepath.join(dir, "root.pid"))
      assert wait_pid_dead(root_pid, dir)
      assert elapsed < 5000
    }
  }
}

fn is_windows() -> Bool {
  case envoy.get("OS") {
    Ok(value) -> string.contains(string.lowercase(value), "windows")
    Error(_) -> False
  }
}

fn elapsed_ms(start: timestamp.Timestamp) -> Int {
  timestamp.difference(start, timestamp.system_time())
  |> duration.to_milliseconds
}

fn pid_alive(pid: Int) -> Bool {
  let pid_string = int.to_string(pid)
  case
    shellout.command(
      run: "ps",
      with: ["-A", "-o", "pid=,stat="],
      in: ".",
      opt: [],
    )
  {
    Ok(output) -> {
      output
      |> string.split("\n")
      |> list.any(fn(line) {
        case
          line
          |> string.trim()
          |> string.split(" ")
          |> list.filter(fn(part) { part != "" })
        {
          [found_pid, state, ..] -> {
            found_pid == pid_string && !string.starts_with(state, "Z")
          }
          _ -> False
        }
      })
    }
    Error(_) -> False
  }
}

fn wait_pid_dead(pid: Int, dir: String) -> Bool {
  wait_pid_dead_loop(pid, dir, 100)
}

fn wait_pid_dead_loop(pid: Int, dir: String, attempts: Int) -> Bool {
  case pid_alive(pid) {
    False -> True
    True if attempts == 0 -> False
    True -> {
      let _ = shellout.command("sleep", ["0.02"], dir, [])
      wait_pid_dead_loop(pid, dir, attempts - 1)
    }
  }
}

fn kill_pid(pid: Int) -> Nil {
  let _ =
    shellout.command(
      run: "kill",
      with: ["-KILL", int.to_string(pid)],
      in: ".",
      opt: [],
    )
  Nil
}

fn start_bystander(dir: String) -> Int {
  let assert Ok(output) =
    shellout.command(
      run: "sh",
      with: ["-c", "sleep 30 </dev/null >/dev/null 2>&1 & echo $!"],
      in: dir,
      opt: [],
    )

  let assert Ok(pid) = int.parse(string.trim(output))
  pid
}

fn read_pid_file(path: String) -> Int {
  let assert Ok(contents) = simplifile.read(path)
  let assert Ok(value) = int.parse(string.trim(contents))
  value
}
