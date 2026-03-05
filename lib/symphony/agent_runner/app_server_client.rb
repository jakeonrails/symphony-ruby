require "json"
require "open3"
require "timeout"

module Symphony
  module AgentRunner
    class AppServerClient
      attr_reader :pid, :thread_id

      def initialize(command:, workspace_path:, read_timeout_ms: 5_000)
        @command = command
        @workspace_path = workspace_path
        @read_timeout_ms = read_timeout_ms
        @stdin = nil
        @stdout = nil
        @stderr = nil
        @wait_thread = nil
        @pid = nil
        @thread_id = nil
        @request_id = 0
        @mutex = Mutex.new
        @stderr_thread = nil
      end

      def launch!
        @stdin, @stdout, @stderr, @wait_thread = Open3.popen3(
          "bash", "-lc", @command,
          chdir: @workspace_path,
          pgroup: true
        )
        @pid = @wait_thread.pid.to_s

        # Drain stderr in a background thread
        @stderr_thread = Thread.new do
          while (line = @stderr.gets)
            Logging.debug("agent stderr", pid: @pid, line: line.chomp)
          end
        rescue IOError
          # stream closed
        end

        self
      end

      def initialize_handshake!
        # 1. initialize
        resp = send_request("initialize", {
          "clientInfo" => { "name" => "symphony", "version" => Symphony::VERSION },
          "capabilities" => {}
        })

        # 2. initialized notification
        send_notification("initialized", {})

        resp
      end

      def start_thread!(approval_policy: nil, sandbox: nil)
        params = { "cwd" => @workspace_path }
        params["approvalPolicy"] = approval_policy if approval_policy
        params["sandbox"] = sandbox if sandbox

        resp = send_request("thread/start", params)
        @thread_id = resp.dig("result", "thread", "id") || resp.dig("result", "threadId")
        resp
      end

      def start_turn!(prompt:, title: nil, approval_policy: nil, sandbox_policy: nil)
        params = {
          "threadId" => @thread_id,
          "input" => [{ "type" => "text", "text" => prompt }],
          "cwd" => @workspace_path
        }
        params["title"] = title if title
        params["approvalPolicy"] = approval_policy if approval_policy
        params["sandboxPolicy"] = sandbox_policy if sandbox_policy

        resp = send_request("turn/start", params)
        turn_id = resp.dig("result", "turn", "id") || resp.dig("result", "turnId")
        { response: resp, turn_id: turn_id }
      end

      def stream_turn(turn_timeout_ms: 3_600_000, &block)
        deadline = Time.now + (turn_timeout_ms / 1000.0)

        loop do
          remaining = deadline - Time.now
          if remaining <= 0
            return { status: :timed_out, error: "turn_timeout" }
          end

          line = read_line(timeout_ms: [remaining * 1000, @read_timeout_ms].min.to_i)
          next unless line

          msg = parse_message(line)
          next unless msg

          yield msg if block_given?

          method = msg["method"]
          case method
          when "turn/completed"
            return { status: :completed, message: msg }
          when "turn/failed"
            return { status: :failed, message: msg, error: "turn_failed" }
          when "turn/cancelled"
            return { status: :cancelled, message: msg, error: "turn_cancelled" }
          when "turn/requiresInput"
            # Auto-respond to avoid stall
            return { status: :input_required, message: msg, error: "turn_input_required" }
          when "turn/requiresApproval"
            handle_approval(msg)
          end
        end
      rescue IOError, Errno::EPIPE
        { status: :failed, error: "port_exit" }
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

      private

      def next_id
        @mutex.synchronize { @request_id += 1 }
      end

      def send_request(method, params)
        id = next_id
        msg = { "id" => id, "method" => method, "params" => params }
        write_message(msg)
        read_response(id)
      end

      def send_notification(method, params)
        msg = { "method" => method, "params" => params }
        write_message(msg)
      end

      def write_message(msg)
        json = JSON.generate(msg)
        @stdin.puts(json)
        @stdin.flush
      end

      def read_response(expected_id)
        timeout_sec = @read_timeout_ms / 1000.0
        deadline = Time.now + timeout_sec

        loop do
          remaining = deadline - Time.now
          raise AgentError.new("response_timeout", "Timed out waiting for response #{expected_id}") if remaining <= 0

          line = read_line(timeout_ms: (remaining * 1000).to_i)
          next unless line

          msg = parse_message(line)
          next unless msg

          if msg["id"] == expected_id
            if msg["error"]
              raise AgentError.new("response_error", msg["error"].to_s)
            end
            return msg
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
        Logging.debug("Malformed JSON from agent", line: line.chomp)
        nil
      end

      def handle_approval(msg)
        # Auto-approve by default per spec recommendation
        approval_id = msg.dig("params", "id") || msg["id"]
        send_notification("turn/approve", { "id" => approval_id })
      end
    end

    class AgentError < StandardError
      attr_reader :code

      def initialize(code, message = nil)
        @code = code
        super(message || code)
      end
    end
  end
end
