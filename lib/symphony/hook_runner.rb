require "open3"
require "timeout"

module Symphony
  class HookRunner
    HOOK_TYPES = %i[after_create before_run after_run before_remove].freeze

    # Hook failure semantics:
    # after_create  -> fatal to workspace creation
    # before_run    -> fatal to current attempt
    # after_run     -> logged and ignored
    # before_remove -> logged and ignored
    FATAL_HOOKS = %i[after_create before_run].freeze

    def initialize(config)
      @hooks = config.hooks
      @timeout_ms = [config.hooks["timeout_ms"] || 60_000, 1].max
    end

    def run(hook_type, workspace_path:, env: {})
      hook_type = hook_type.to_sym
      script = @hooks[hook_type.to_s]
      return true unless script && !script.strip.empty?

      Logging.info("Running hook", hook: hook_type, workspace: workspace_path)

      timeout_sec = @timeout_ms / 1000.0
      success = false

      begin
        Timeout.timeout(timeout_sec) do
          stdout, stderr, status = Open3.capture3(
            env.transform_keys(&:to_s),
            "sh", "-lc", script,
            chdir: workspace_path
          )
          success = status.success?

          unless success
            Logging.warn("Hook failed",
              hook: hook_type,
              exit_code: status.exitstatus,
              stderr: stderr.to_s[0..500])
          end
        end
      rescue Timeout::Error
        Logging.error("Hook timed out", hook: hook_type, timeout_ms: @timeout_ms)
        success = false
      rescue => e
        Logging.error("Hook error", hook: hook_type, error: e.message)
        success = false
      end

      if !success && FATAL_HOOKS.include?(hook_type)
        raise HookError, "Fatal hook #{hook_type} failed in #{workspace_path}"
      end

      success
    end
  end

  class HookError < StandardError; end
end
