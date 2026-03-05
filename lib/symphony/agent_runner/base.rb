module Symphony
  module AgentRunner
    class Base
      def start_session(workspace_path:, prompt:, issue:, config:)
        raise NotImplementedError
      end

      def send_turn(thread_id:, prompt:, workspace_path:, issue:, config:)
        raise NotImplementedError
      end

      def stop
        raise NotImplementedError
      end

      def alive?
        raise NotImplementedError
      end
    end
  end
end
