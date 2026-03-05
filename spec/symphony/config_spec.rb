require "spec_helper"

RSpec.describe Symphony::Config do
  describe "defaults" do
    it "provides default values" do
      config = described_class.new({})

      expect(config.tracker["kind"]).to eq("linear")
      expect(config.polling["interval_ms"]).to eq(30_000)
      expect(config.agent["max_concurrent_agents"]).to eq(10)
      expect(config.agent["max_turns"]).to eq(20)
      expect(config.agent["max_retry_backoff_ms"]).to eq(300_000)
      expect(config.claude["turn_timeout_ms"]).to eq(3_600_000)
      expect(config.claude["read_timeout_ms"]).to eq(5_000)
      expect(config.claude["permission_mode"]).to eq("acceptEdits")
      expect(config.agent["stall_timeout_ms"]).to eq(300_000)
      expect(config.agent["runner"]).to eq("claude")
    end
  end

  describe "$VAR resolution" do
    it "resolves environment variables" do
      ENV["TEST_API_KEY"] = "resolved-key"
      config = described_class.new({ "tracker" => { "api_key" => "$TEST_API_KEY" } })
      expect(config.tracker["api_key"]).to eq("resolved-key")
    ensure
      ENV.delete("TEST_API_KEY")
    end

    it "keeps $VAR if env var not set" do
      config = described_class.new({ "tracker" => { "api_key" => "$NONEXISTENT_VAR" } })
      expect(config.tracker["api_key"]).to eq("$NONEXISTENT_VAR")
    end
  end

  describe "~ expansion" do
    it "expands ~ in workspace root" do
      config = described_class.new({ "workspace" => { "root" => "~/my_workspaces" } })
      expect(config.workspace["root"]).to eq(File.expand_path("~/my_workspaces"))
    end
  end

  describe "type coercion" do
    it "coerces string numbers to integers" do
      config = described_class.new({ "polling" => { "interval_ms" => "5000" } })
      expect(config.polling["interval_ms"]).to eq(5000)
    end
  end

  describe "#active_states" do
    it "parses comma-separated string" do
      config = described_class.new({})
      expect(config.active_states).to eq(["Todo", "In Progress"])
    end

    it "accepts array" do
      config = described_class.new({ "tracker" => { "active_states" => ["Custom", "States"] } })
      expect(config.active_states).to eq(["Custom", "States"])
    end
  end

  describe "#terminal_states" do
    it "parses defaults" do
      config = described_class.new({})
      expect(config.terminal_states).to include("Closed", "Done")
    end
  end

  describe "#max_concurrent_agents_by_state" do
    it "normalizes state keys" do
      config = described_class.new({
        "agent" => { "max_concurrent_agents_by_state" => { "In Progress" => 3 } }
      })
      expect(config.max_concurrent_agents_by_state["in progress"]).to eq(3)
    end
  end

  describe "#validate!" do
    it "raises for unsupported tracker kind" do
      config = described_class.new({ "tracker" => { "kind" => "jira" } })
      expect { config.validate! }.to raise_error(Symphony::ConfigError, /tracker.kind/)
    end

    it "raises for missing api_key" do
      config = described_class.new({ "tracker" => { "kind" => "linear", "api_key" => "" } })
      expect { config.validate! }.to raise_error(Symphony::ConfigError, /api_key/)
    end

    it "raises for missing project_slug" do
      config = described_class.new({
        "tracker" => { "kind" => "linear", "api_key" => "key", "project_slug" => "" }
      })
      expect { config.validate! }.to raise_error(Symphony::ConfigError, /project_slug/)
    end

    it "passes with valid config" do
      config = build_config
      expect(config.validate!).to eq(true)
    end
  end
end
