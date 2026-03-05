require "spec_helper"

RSpec.describe Symphony::WorkflowLoader do
  describe "#load!" do
    it "parses YAML front matter and prompt body" do
      path = create_workflow(
        front_matter: { "tracker" => { "kind" => "linear" } },
        body: "Hello {{ issue.title }}"
      )

      loader = described_class.new(path)
      loader.load!

      expect(loader.front_matter).to eq({ "tracker" => { "kind" => "linear" } })
      expect(loader.prompt_body).to eq("Hello {{ issue.title }}")
    ensure
      File.delete(path) if path && File.exist?(path)
    end

    it "handles workflow with no front matter" do
      path = File.join(Dir.tmpdir, "no_fm_#{rand(100_000)}.md")
      File.write(path, "Just a prompt body")

      loader = described_class.new(path)
      loader.load!

      expect(loader.front_matter).to eq({})
      expect(loader.prompt_body).to eq("Just a prompt body")
    ensure
      File.delete(path) if path && File.exist?(path)
    end

    it "raises WorkflowError for missing file" do
      loader = described_class.new("/nonexistent/path.md")
      expect { loader.load! }.to raise_error(Symphony::WorkflowError, /not found/)
    end

    it "raises WorkflowError for invalid YAML" do
      path = File.join(Dir.tmpdir, "bad_yaml_#{rand(100_000)}.md")
      File.write(path, "---\n  invalid: yaml: :\n---\nbody")

      loader = described_class.new(path)
      expect { loader.load! }.to raise_error(Symphony::WorkflowError, /Invalid YAML/)
    ensure
      File.delete(path) if path && File.exist?(path)
    end

    it "supports reload" do
      path = create_workflow(
        front_matter: { "version" => 1 },
        body: "v1"
      )

      loader = described_class.new(path)
      loader.load!
      expect(loader.prompt_body).to eq("v1")

      File.write(path, "---\nversion: 2\n---\nv2")
      loader.reload!
      expect(loader.prompt_body).to eq("v2")
    ensure
      File.delete(path) if path && File.exist?(path)
    end

    context "workflow path precedence" do
      it "uses explicit path" do
        path = create_workflow(front_matter: {}, body: "explicit")
        loader = described_class.new(path)
        loader.load!
        expect(loader.prompt_body).to eq("explicit")
      ensure
        File.delete(path) if path && File.exist?(path)
      end
    end
  end
end
