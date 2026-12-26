-module(rarasek_process_ffi).

-export([run_with_timeout/4, is_stdout_terminal/0]).

-define(GRACEFUL_TERMINATION_MS, 200).
-define(KILL_WAIT_MS, 2000).

is_stdout_terminal() ->
    try io:getopts(standard_io) of
        {error, _} -> false;
        Options -> proplists:get_value(terminal, Options, false)
    catch
        _:_ -> false
    end.

%% Returns:
%%   {completed, Output}            on exit status 0
%%   {failed, Status, Output}       on non-zero exit status
%%   {timed_out, Output}            when the timeout expires
run_with_timeout(Command, Args, Dir, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    case resolve_executable(Command, Dir) of
        {error, Message} ->
            {failed, 1, Message};
        {ok, Executable} ->
            run_executable(Executable, Args, Dir, Deadline)
    end.

run_executable(Executable, Args, Dir, Deadline) ->
    PortSettings = [
        {args, Args},
        {cd, Dir},
        eof,
        exit_status,
        hide,
        in,
        stderr_to_stdout,
        stream,
        binary
    ],
    try open_port({spawn_executable, Executable}, PortSettings) of
        Port ->
            collect(Port, <<>>, Deadline)
    catch
        error:badarg ->
            {failed, 1, <<"Could not start command\n">>}
    end.

collect(Port, Output, Deadline) ->
    Remaining = max(0, Deadline - erlang:monotonic_time(millisecond)),
    receive
        {Port, {data, Data}} ->
            collect(Port, <<Output/binary, Data/binary>>, Deadline);
        {Port, eof} ->
            collect(Port, Output, Deadline);
        {Port, {exit_status, 0}} ->
            close_port(Port),
            {completed, Output};
        {Port, {exit_status, Status}} ->
            close_port(Port),
            {failed, Status, Output};
        {'EXIT', Port, _Reason} ->
            {failed, 1, Output}
    after Remaining ->
        timeout_port(Port, Output)
    end.

timeout_port(Port, Output) ->
    case erlang:port_info(Port, os_pid) of
        {os_pid, Pid} ->
            terminate_process_tree(Port, Pid, Output);
        undefined ->
            close_port(Port),
            {timed_out, Output}
    end.

terminate_process_tree(Port, Pid, Output) ->
    case os:type() of
        {win32, _} ->
            send_windows_kill(Pid),
            FinalOutput = wait_for_exit_output(Port, Output, ?KILL_WAIT_MS),
            close_port(Port),
            {timed_out, FinalOutput};
        _ ->
            send_unix_signal(Pid, "TERM"),
            case wait_for_exit(Port, Output, ?GRACEFUL_TERMINATION_MS) of
                {exited, FinalOutput} ->
                    %% There may still be descendants in the process group
                    %% that ignored SIGTERM.
                    send_unix_signal(Pid, "KILL"),
                    close_port(Port),
                    {timed_out, FinalOutput};
                {timed_out, PartialOutput} ->
                    send_unix_signal(Pid, "KILL"),
                    FinalOutput = wait_for_exit_output(
                        Port,
                        PartialOutput,
                        ?KILL_WAIT_MS
                    ),
                    close_port(Port),
                    {timed_out, FinalOutput}
            end
    end.

wait_for_exit_output(Port, Output, TimeoutMs) ->
    case wait_for_exit(Port, Output, TimeoutMs) of
        {exited, FinalOutput} -> FinalOutput;
        {timed_out, FinalOutput} -> FinalOutput
    end.

wait_for_exit(Port, Output, TimeoutMs) ->
    Deadline = erlang:monotonic_time(millisecond) + TimeoutMs,
    wait_for_exit_loop(Port, Output, Deadline).

wait_for_exit_loop(Port, Output, Deadline) ->
    Remaining = max(0, Deadline - erlang:monotonic_time(millisecond)),
    receive
        {Port, {data, Data}} ->
            wait_for_exit_loop(
                Port,
                <<Output/binary, Data/binary>>,
                Deadline
            );
        {Port, eof} ->
            wait_for_exit_loop(Port, Output, Deadline);
        {Port, {exit_status, _Status}} ->
            {exited, Output};
        {'EXIT', Port, _Reason} ->
            {exited, Output}
    after Remaining ->
        {timed_out, Output}
    end.

send_unix_signal(Pid, Signal) ->
    Command = "kill -" ++ Signal ++ " -" ++ integer_to_list(Pid) ++
        " 2>/dev/null",
    _ = os:cmd(Command),
    ok.

send_windows_kill(Pid) ->
    Command = "taskkill /F /T /PID " ++ integer_to_list(Pid) ++
        " >NUL 2>&1",
    _ = os:cmd(Command),
    ok.

close_port(Port) ->
    try port_close(Port) catch _:_ -> ok end,
    flush_port(Port),
    ok.

flush_port(Port) ->
    receive
        {Port, _Message} ->
            flush_port(Port);
        {'EXIT', Port, _Reason} ->
            flush_port(Port)
    after 0 ->
        ok
    end.

resolve_executable(Command, Dir) ->
    Which = case os_which(Command) of
        {error, _} ->
            os_which(filename:join(Dir, Command));
        {ok, _} = Ok ->
            Ok
    end,
    case Which of
        {error, Error} ->
            {error, Error};
        {ok, Executable} ->
            {ok, binary_to_list(Executable)}
    end.

os_which(Command) ->
    CommandChars = binary_to_list(Command),
    {Result, OutputChars} =
        case os:find_executable(CommandChars) of
            false ->
                case filelib:is_file(CommandChars) of
                    false ->
                        ExecutableError =
                            "command `" ++ CommandChars ++ "` not found\n",
                        {error, ExecutableError};
                    true ->
                        {ok, CommandChars}
                end;
            Executable ->
                {ok, Executable}
        end,
    {Result, list_to_binary(OutputChars)}.
