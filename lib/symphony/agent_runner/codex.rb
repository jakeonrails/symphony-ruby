module Symphony
  module AgentRunner
    # Codex agent runner using the JSON-RPC app-server protocol over stdio.
    # This is the original protocol from the Symphony spec.
    class Codex < Base
      def initialize(config)
        @config = config
        @command = config.codex["command"] || "codex app-server"
        @read_timeout_ms = config.codex["read_timeout_ms"] || 5_000
        @turn_timeout_ms = config.codex["turn_timeout_ms"] || 3_600_000
        @approval_policy = config.codex["approval_policy"]
        @sandbox = config.codex["thread_sandbox"]
        @sandbox_policy = config.codex["turn_sandbox_policy"]
        @client = nil
      end

      def start_session(workspace_path:, prompt:, issue:, config: nil)
        @client = AppServerClient.new(
          command: @command,
          workspace_path: workspace_path,
          read_timeout_ms: @read_timeout_ms
        )
        @client.launch!
        @client.initialize_handshake!
        @client.start_thread!(
          approval_policy: @approval_policy,
          sandbox: @sandbox
        )

        title = "#{issue.identifier}: #{issue.title}"
        result = @client.start_turn!(
          prompt: prompt,
          title: title,
          approval_policy: @approval_policy,
          sandbox_policy: @sandbox_policy ? { "type" => @sandbox_policy } : nil
        )

        session = LiveSession.new(
          thread_id: @client.thread_id,
          turn_id: result[:turn_id],
          agent_pid: @client.pid,
          last_agent_timestamp: Time.now,
          turn_count: 1
        )
        session.session_id = "#{session.thread_id}-#{session.turn_id}"

        { session: session, client: @client }
      end

      def stream_turn(&block)
        @client.stream_turn(turn_timeout_ms: @turn_timeout_ms, &block)
      end

      def send_continuation(thread_id:, prompt:, workspace_path:, issue:)
        title = "#{issue.identifier}: #{issue.title}"
        @client.start_turn!(
          prompt: prompt,
          title: title,
          approval_policy: @approval_policy,
          sandbox_policy: @sandbox_policy ? { "type" => @sandbox_policy } : nil
        )
      end

      def stop
        @client&.stop
      end

      def alive?
        @client&.alive? || false
      end

      def pid
        @client&.pid
      end
    end
  end
end
