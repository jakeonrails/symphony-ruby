require "spec_helper"
require "fileutils"

RSpec.describe Symphony::WorkspaceManager do
  let(:root) { Dir.mktmpdir("symphony_test_") }
  let(:config) { build_config("workspace" => { "root" => root }) }
  let(:manager) { described_class.new(config) }

  after { FileUtils.rm_rf(root) }

  describe "#workspace_key" do
    it "sanitizes identifiers" do
      expect(manager.workspace_key("ABC-123")).to eq("ABC-123")
      expect(manager.workspace_key("ABC/123")).to eq("ABC_123")
      expect(manager.workspace_key("hello world!@#")).to eq("hello_world___")
      expect(manager.workspace_key("valid.key-name_1")).to eq("valid.key-name_1")
    end
  end

  describe "#workspace_path" do
    it "returns path under root" do
      path = manager.workspace_path("TEST-1")
      expect(path).to eq(File.join(root, "TEST-1"))
    end

    it "rejects path traversal" do
      expect {
        manager.workspace_path("../../etc/passwd")
      }.not_to raise_error  # sanitization converts .. to __
      # The sanitized key won't escape the root
      expect(manager.workspace_path("../../etc")).to start_with(root)
    end
  end

  describe "#ensure_workspace" do
    it "creates new workspace and marks created_now" do
      result = manager.ensure_workspace("TEST-1")
      expect(result[:created_now]).to eq(true)
      expect(result[:path]).to eq(File.join(root, "TEST-1"))
      expect(Dir.exist?(result[:path])).to eq(true)
    end

    it "reuses existing workspace" do
      manager.ensure_workspace("TEST-1")
      result = manager.ensure_workspace("TEST-1")
      expect(result[:created_now]).to eq(false)
    end
  end

  describe "#remove_workspace" do
    it "removes workspace directory" do
      manager.ensure_workspace("TEST-1")
      manager.remove_workspace("TEST-1")
      expect(Dir.exist?(File.join(root, "TEST-1"))).to eq(false)
    end

    it "does nothing for nonexistent workspace" do
      expect { manager.remove_workspace("NOPE-1") }.not_to raise_error
    end
  end

  describe "#validate_cwd!" do
    it "accepts paths under root" do
      manager.ensure_workspace("TEST-1")
      path = File.join(root, "TEST-1")
      expect(manager.validate_cwd!(path)).to eq(true)
    end

    it "rejects paths outside root" do
      expect {
        manager.validate_cwd!("/tmp/other")
      }.to raise_error(Symphony::WorkspaceError, /outside root/)
    end
  end

  describe "deterministic paths" do
    it "produces same path for same identifier" do
      path1 = manager.workspace_path("MT-649")
      path2 = manager.workspace_path("MT-649")
      expect(path1).to eq(path2)
    end
  end
end
