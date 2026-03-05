require "tmpdir"

module Symphony
  class Config
    DEFAULTS = {
      "tracker" => {
        "kind" => "linear",
        "endpoint" => "https://api.linear.app/graphql",
        "active_states" => "Todo, In Progress",
        "terminal_states" => "Closed, Cancelled, Canceled, Duplicate, Done"
      },
      "polling" => {
        "interval_ms" => 30_000
      },
      "workspace" => {
        "root" => File.join(Dir.tmpdir, "symphony_workspaces")
      },
      "hooks" => {
        "timeout_ms" => 60_000
      },
      "agent" => {
        "runner" => "claude",
        "max_concurrent_agents" => 10,
        "max_turns" => 20,
        "max_retry_backoff_ms" => 300_000,
        "stall_timeout_ms" => 300_000
      },
      "claude" => {
        "command" => "claude",
        "permission_mode" => "acceptEdits",
        "turn_timeout_ms" => 3_600_000,
        "read_timeout_ms" => 5_000
      },
      "codex" => {
        "command" => "codex app-server",
        "turn_timeout_ms" => 3_600_000,
        "read_timeout_ms" => 5_000
      },
      "server" => {}
    }.freeze

    attr_reader :data

    def initialize(front_matter = {})
      @data = deep_merge(DEFAULTS, front_matter || {})
      resolve_env_vars!(@data)
      expand_paths!
      coerce_types!
    end

    def tracker
      @data["tracker"]
    end

    def polling
      @data["polling"]
    end

    def workspace
      @data["workspace"]
    end

    def hooks
      @data["hooks"]
    end

    def agent
      @data["agent"]
    end

    def claude
      @data["claude"]
    end

    def codex
      @data["codex"]
    end

    def server
      @data["server"]
    end

    def active_states
      parse_state_list(tracker["active_states"])
    end

    def terminal_states
      parse_state_list(tracker["terminal_states"])
    end

    def max_concurrent_agents_by_state
      raw = agent["max_concurrent_agents_by_state"] || {}
      raw.transform_keys { |k| k.to_s.strip.downcase }
    end

    def validate!
      raise ConfigError, "tracker.kind must be 'linear'" unless tracker["kind"] == "linear"
      raise ConfigError, "tracker.api_key is required" if resolve_value(tracker["api_key"]).to_s.empty?
      raise ConfigError, "tracker.project_slug is required" if tracker["project_slug"].to_s.empty?
      true
    end

    private

    def parse_state_list(val)
      case val
      when Array then val.map(&:to_s).map(&:strip)
      when String then val.split(",").map(&:strip)
      else []
      end
    end

    def deep_merge(base, override)
      base.each_with_object(override.dup) do |(k, v), result|
        if v.is_a?(Hash) && result[k].is_a?(Hash)
          result[k] = deep_merge(v, result[k])
        else
          result[k] = result.key?(k) ? result[k] : v
        end
      end
    end

    def resolve_env_vars!(obj)
      case obj
      when Hash
        obj.each { |k, v| obj[k] = resolve_env_vars!(v) }
      when Array
        obj.map! { |v| resolve_env_vars!(v) }
      when String
        resolve_value(obj)
      else
        obj
      end
    end

    def resolve_value(val)
      return val unless val.is_a?(String)
      return val unless val.start_with?("$")

      env_name = val[1..]
      ENV.fetch(env_name) { val }
    end

    def expand_paths!
      if @data["workspace"]["root"]
        root = @data["workspace"]["root"].to_s
        root = root.sub(/\A~/, Dir.home)
        @data["workspace"]["root"] = File.expand_path(root)
      end
    end

    def coerce_types!
      coerce_int!(@data["polling"], "interval_ms")
      coerce_int!(@data["hooks"], "timeout_ms")
      coerce_int!(@data["agent"], "max_concurrent_agents")
      coerce_int!(@data["agent"], "max_turns")
      coerce_int!(@data["agent"], "max_retry_backoff_ms")
      coerce_int!(@data["agent"], "stall_timeout_ms")
      coerce_int!(@data["claude"], "turn_timeout_ms")
      coerce_int!(@data["claude"], "read_timeout_ms")
      coerce_int!(@data["codex"], "turn_timeout_ms")
      coerce_int!(@data["codex"], "read_timeout_ms")
      coerce_int!(@data["server"], "port") if @data["server"]["port"]

      # Coerce per-state concurrency map values
      if @data["agent"]["max_concurrent_agents_by_state"].is_a?(Hash)
        @data["agent"]["max_concurrent_agents_by_state"].transform_values! { |v| v.to_i }
      end
    end

    def coerce_int!(hash, key)
      return unless hash.is_a?(Hash) && hash.key?(key)
      hash[key] = hash[key].to_i
    end
  end

  class ConfigError < StandardError; end
end
