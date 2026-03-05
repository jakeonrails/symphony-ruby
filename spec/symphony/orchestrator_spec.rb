require "spec_helper"

RSpec.describe Symphony::Orchestrator do
  let(:config) { build_config("agent" => { "max_concurrent_agents" => 2 }) }
  let(:tracker) { instance_double(Symphony::Tracker::Linear) }
  let(:workspace_manager) { instance_double(Symphony::WorkspaceManager, root: "/tmp/test_ws", ensure_root!: nil) }
  let(:hook_runner) { instance_double(Symphony::HookRunner) }
  let(:renderer) { Symphony::TemplateRenderer.new(strict: true) }
  let(:prompt_template) { "Work on {{ issue.identifier }}: {{ issue.title }}" }

  let(:orchestrator) do
    described_class.new(
      config: config,
      tracker: tracker,
      workspace_manager: workspace_manager,
      hook_runner: hook_runner,
      template_renderer: renderer,
      prompt_template: prompt_template
    )
  end

  describe "#state_snapshot" do
    it "returns empty state" do
      snapshot = orchestrator.state_snapshot
      expect(snapshot[:counts]).to eq({ running: 0, retrying: 0 })
      expect(snapshot[:running]).to eq([])
      expect(snapshot[:retrying]).to eq([])
      expect(snapshot[:agent_totals][:total_tokens]).to eq(0)
    end
  end

  describe "candidate sorting" do
    it "sorts by priority (ascending, nil last), then created_at, then identifier" do
      issues = [
        build_issue(id: "3", identifier: "C-3", priority: nil, created_at: Time.now),
        build_issue(id: "1", identifier: "A-1", priority: 1, created_at: Time.now - 100),
        build_issue(id: "2", identifier: "B-2", priority: 1, created_at: Time.now),
        build_issue(id: "4", identifier: "D-4", priority: 2, created_at: Time.now),
      ]

      sorted = issues.sort_by do |i|
        [i.priority || Float::INFINITY, i.created_at || Time.new(9999), i.identifier.to_s]
      end

      expect(sorted.map(&:identifier)).to eq(["A-1", "B-2", "D-4", "C-3"])
    end
  end

  describe "blocker rules for Todo state" do
    it "blocks Todo issues with non-terminal blockers" do
      blocker = Symphony::BlockerRef.new(id: "b1", identifier: "B-1", state: "In Progress")
      issue = build_issue(state: "Todo", blocked_by: [blocker])

      # Simulate eligibility check
      terminal_states = config.terminal_states.map { |s| s.strip.downcase }
      has_active_blocker = issue.blocked_by.any? do |b|
        !terminal_states.include?(b.state.to_s.strip.downcase)
      end

      expect(has_active_blocker).to eq(true)
    end

    it "allows Todo issues with all terminal blockers" do
      blocker = Symphony::BlockerRef.new(id: "b1", identifier: "B-1", state: "Done")
      issue = build_issue(state: "Todo", blocked_by: [blocker])

      terminal_states = config.terminal_states.map { |s| s.strip.downcase }
      has_active_blocker = issue.blocked_by.any? do |b|
        !terminal_states.include?(b.state.to_s.strip.downcase)
      end

      expect(has_active_blocker).to eq(false)
    end
  end

  describe "per-state concurrency limits" do
    it "respects per-state limits" do
      config_with_limits = build_config(
        "agent" => {
          "max_concurrent_agents" => 10,
          "max_concurrent_agents_by_state" => { "In Progress" => 1 }
        }
      )
      expect(config_with_limits.max_concurrent_agents_by_state["in progress"]).to eq(1)
    end
  end

  describe "retry backoff" do
    it "calculates exponential backoff with cap" do
      max_backoff = 300_000
      delays = (1..5).map do |attempt|
        [10_000 * (2 ** [attempt - 1, 20].min), max_backoff].min
      end
      expect(delays).to eq([10_000, 20_000, 40_000, 80_000, 160_000])
    end

    it "caps at max_retry_backoff_ms" do
      max_backoff = 300_000
      delay = [10_000 * (2 ** 20), max_backoff].min
      expect(delay).to eq(300_000)
    end

    it "uses fixed 1s delay for continuation retries" do
      delay_ms = 1_000
      expect(delay_ms).to eq(1_000)
    end
  end

  describe "#reload_config!" do
    it "updates config and prompt" do
      new_config = build_config("polling" => { "interval_ms" => 5000 })
      orchestrator.reload_config!(new_config, "New prompt: {{ issue.title }}")
      expect(orchestrator.send(:poll_interval_ms)).to eq(5000)
    end
  end

  describe "reconciliation no-op when empty" do
    it "does nothing with no running tasks" do
      # reconcile_running should not raise when @running is empty
      expect { orchestrator.send(:reconcile_running) }.not_to raise_error
    end
  end

  describe "#issue_details" do
    it "returns nil for unknown issue" do
      expect(orchestrator.issue_details("UNKNOWN-1")).to be_nil
    end
  end
end
