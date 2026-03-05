require "spec_helper"

RSpec.describe Symphony::AgentRunner::AppServerClient do
  describe "message parsing" do
    it "parses valid JSON lines" do
      client = described_class.new(command: "echo", workspace_path: "/tmp")
      msg = client.send(:parse_message, '{"id":1,"result":{"ok":true}}')
      expect(msg).to eq({ "id" => 1, "result" => { "ok" => true } })
    end

    it "returns nil for empty lines" do
      client = described_class.new(command: "echo", workspace_path: "/tmp")
      expect(client.send(:parse_message, "")).to be_nil
      expect(client.send(:parse_message, nil)).to be_nil
    end

    it "returns nil for invalid JSON" do
      client = described_class.new(command: "echo", workspace_path: "/tmp")
      expect(client.send(:parse_message, "not json")).to be_nil
    end
  end

  describe "request ID generation" do
    it "increments request IDs" do
      client = described_class.new(command: "echo", workspace_path: "/tmp")
      id1 = client.send(:next_id)
      id2 = client.send(:next_id)
      expect(id2).to eq(id1 + 1)
    end
  end

  describe "handshake sequence (Codex app-server protocol)" do
    it "sends initialize, initialized, thread/start, turn/start in order" do
      stdin = StringIO.new
      stdout_responses = [
        '{"id":1,"result":{"capabilities":{}}}',
        '{"id":2,"result":{"thread":{"id":"thread-123"}}}',
        '{"id":3,"result":{"turn":{"id":"turn-456"}}}'
      ].join("\n") + "\n"
      stdout = StringIO.new(stdout_responses)
      stderr = StringIO.new("")

      wait_thread = double("wait_thread", pid: 12345, alive?: true)

      client = described_class.new(command: "test", workspace_path: "/tmp/ws", read_timeout_ms: 1000)

      allow(Open3).to receive(:popen3).and_return([stdin, stdout, stderr, wait_thread])
      client.launch!

      client.initialize_handshake!
      client.start_thread!

      result = client.start_turn!(prompt: "Hello", title: "TEST-1: Fix bug")

      expect(result[:turn_id]).to eq("turn-456")
      expect(client.thread_id).to eq("thread-123")

      # Verify messages sent to stdin
      stdin.rewind
      messages = stdin.read.split("\n").map { |l| JSON.parse(l) }
      expect(messages[0]["method"]).to eq("initialize")
      expect(messages[1]["method"]).to eq("initialized")
      expect(messages[2]["method"]).to eq("thread/start")
      expect(messages[3]["method"]).to eq("turn/start")
      expect(messages[3]["params"]["input"].first["text"]).to eq("Hello")
    end
  end
end

RSpec.describe Symphony::AgentRunner::Claude do
  let(:config) { build_config }

  describe "command construction" do
    it "defaults to claude with stream-json output and prompt as argument" do
      runner = described_class.new(config)
      cmd = runner.send(:build_command, prompt: "Hello world")

      expect(cmd).to include("claude")
      expect(cmd).to include("-p", "Hello world")
      expect(cmd).to include("--output-format", "stream-json")
      expect(cmd).not_to include("--input-format")
      expect(cmd).to include("--verbose")
    end

    it "includes --resume when session ID is provided" do
      runner = described_class.new(config)
      cmd = runner.send(:build_command, prompt: "Continue", resume_session: "abc-123")

      expect(cmd).to include("--resume", "abc-123")
    end
  end

  describe "message parsing" do
    it "parses NDJSON messages" do
      runner = described_class.new(config)
      msg = runner.send(:parse_message, '{"type":"system","subtype":"init","session_id":"abc"}')
      expect(msg["type"]).to eq("system")
      expect(msg["session_id"]).to eq("abc")
    end

    it "returns nil for non-JSON" do
      runner = described_class.new(config)
      expect(runner.send(:parse_message, "not json")).to be_nil
    end
  end
end
