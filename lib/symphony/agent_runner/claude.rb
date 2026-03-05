require "json"
require "open3"
require "timeout"

module Symphony
  module AgentRunner
    # Claude Code agent runner using `claude -p` with stream-json output.
    #
    # Protocol: Claude Code outputs NDJSON on stdout when using --output-format stream-json.
    # Message types: system (init), assistant (responses), user (tool results), result (completion).
    # The prompt is passed as a CLI argument to `claude -p "prompt"`.
    # Continuations use `--resume` with the session ID.
    class Claude < Base
      def initialize(config)
        @config = config
        @read_timeout_ms = config.claude["read_timeout_ms"] || 5_000
        @turn_timeout_ms = config.claude["turn_timeout_ms"] || 3_600_000
        @permission_mode = config.claude["permission_mode"] || "acceptEdits"
        @max_turns = config.agent["max_turns"] || 20
        @stdin = nil
        @stdout = nil
        @stderr = nil
        @wait_thread = nil
        @pid = nil
        @session_id = nil
        @stderr_thread = nil
      end

      def start_session(workspace_path:, prompt:, issue:, config: nil)
        @workspace_path = workspace_path
        cmd = build_command(prompt: prompt)

        # Unset CLAUDECODE to allow spawning claude inside a claude session
        spawn_env = ENV.to_h.merge("CLAUDECODE" => nil)

        @stdin, @stdout, @stderr, @wait_thread = Open3.popen3(
          spawn_env,
          *cmd,
          chdir: workspace_path,
          unsetenv_others: false,
          pgroup: true
        )
        @pid = @wait_thread.pid.to_s

        # Close stdin — prompt was passed as CLI arg
        @stdin.close

        # Drain stderr in background — log at warn level so errors are visible
        @stderr_thread = Thread.new do
          while (line = @stderr.gets)
            line = line.chomp
            next if line.empty?
            Logging.warn("claude stderr", pid: @pid, line: line)
          end
        rescue IOError
          # stream closed
        end

        # Wait for system init message
        @session_id = wait_for_init

        session = LiveSession.new(
          session_id: @session_id,
          thread_id: @session_id,
          turn_id: "1",
          agent_pid: @pid,
          last_agent_timestamp: Time.now,
          turn_count: 1
        )

        { session: session, client: self }
      end

      # Stream messages until we get a `result` message (turn complete).
      # Yields each parsed NDJSON message to the block.
      def stream_turn(turn_timeout_ms: nil, &block)
        timeout = (turn_timeout_ms || @turn_timeout_ms) / 1000.0
        deadline = Time.now + timeout

        loop do
          remaining = deadline - Time.now
          return { status: :timed_out, error: "turn_timeout" } if remaining <= 0

          line = read_line(timeout_ms: [remaining * 1000, @read_timeout_ms].min.to_i)
          next unless line

          msg = parse_message(line)
          next unless msg

          yield msg if block_given?

          case msg["type"]
          when "result"
            if msg["error"]
              return { status: :failed, message: msg, error: msg.dig("error", "message") || "result_error" }
            end
            return { status: :completed, message: msg }
          when "system"
            # System messages (init, hooks) - continue
          when "assistant"
            # Claude's response chunks - continue streaming
          when "user"
            # Tool results flowing back - continue
          end
        end
      rescue IOError, Errno::EPIPE
        { status: :failed, error: "port_exit" }
      end

      def send_continuation(thread_id:, prompt:, workspace_path:, issue:)
        # Stop the current process and start a new one with --resume
        stop

        cmd = build_command(prompt: prompt, resume_session: @session_id)
        spawn_env = ENV.to_h.merge("CLAUDECODE" => nil)

        @stdin, @stdout, @stderr, @wait_thread = Open3.popen3(
          spawn_env,
          *cmd,
          chdir: workspace_path,
          unsetenv_others: false,
          pgroup: true
        )
        @pid = @wait_thread.pid.to_s
        @stdin.close

        @stderr_thread = Thread.new do
          while (line = @stderr.gets)
            line = line.chomp
            next if line.empty?
            Logging.warn("claude stderr", pid: @pid, line: line)
          end
        rescue IOError
          # stream closed
        end

        # Wait for init of the resumed session
        wait_for_init
      end

      def stop
        @stdin&.close rescue nil
        if @pid
          pid = @pid.to_i
          # Kill entire process group (negative PID) so child processes die too
          begin
            Process.kill("TERM", -pid)
          rescue Errno::ESRCH, Errno::ECHILD
            # already dead
          end
          # Wait for exit, escalate to KILL if needed
          unless @wait_thread&.join(5)
            Process.kill("KILL", -pid) rescue nil
            @wait_thread&.join(2)
          end
        end
        @stdout&.close rescue nil
        @stderr&.close rescue nil
        @stderr_thread&.kill rescue nil
      end

      def alive?
        return false unless @wait_thread
        @wait_thread.alive?
      end

      def pid
        @pid
      end

      private

      def build_command(prompt:, resume_session: nil)
        args = [
          "claude",
          "-p", prompt,
          "--output-format", "stream-json",
          "--verbose",
          "--max-turns", @max_turns.to_s
        ]

        if @permission_mode
          args += ["--permission-mode", @permission_mode]
        end

        if resume_session
          args += ["--resume", resume_session]
        end

        args
      end

      def wait_for_init
        timeout_sec = @read_timeout_ms / 1000.0 * 3 # Give more time for startup
        deadline = Time.now + timeout_sec

        loop do
          remaining = deadline - Time.now
          if remaining <= 0
            # Check if process died
            unless @wait_thread&.alive?
              exit_status = @wait_thread&.value
              raise AgentError.new("agent_not_found",
                "Claude process exited during startup (exit code: #{exit_status&.exitstatus})")
            end
            Logging.warn("No init message received from Claude, continuing anyway")
            return "unknown"
          end

          # Check if process died before we get any output
          unless @wait_thread&.alive?
            # Give a moment for stderr to flush
            sleep 0.2
            exit_status = @wait_thread&.value
            raise AgentError.new("agent_not_found",
              "Claude process exited during startup (exit code: #{exit_status&.exitstatus})")
          end

          line = read_line(timeout_ms: [remaining * 1000, 2_000].min.to_i)
          next unless line

          msg = parse_message(line)
          next unless msg

          if msg["type"] == "system" && msg["subtype"] == "init"
            Logging.info("Claude session initialized",
              session_id: msg["session_id"],
              model: msg["model"])
            return msg["session_id"] || "unknown"
          end

          # Hook messages during startup - continue waiting
          if msg["type"] == "system"
            Logging.debug("Claude startup system message", subtype: msg["subtype"])
            next
          end
        end
      end

      def read_line(timeout_ms: 5_000)
        timeout_sec = timeout_ms / 1000.0
        Timeout.timeout(timeout_sec) do
          @stdout.gets
        end
      rescue Timeout::Error
        nil
      end

      def parse_message(line)
        return nil if line.nil? || line.strip.empty?
        JSON.parse(line.strip)
      rescue JSON::ParserError
        Logging.debug("Malformed JSON from claude", line: line.chomp)
        nil
      end
    end
  end
end
