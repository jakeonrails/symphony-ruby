require "yaml"

module Symphony
  class WorkflowLoader
    FRONT_MATTER_PATTERN = /\A---\s*\n(.*?\n)---\s*\n(.*)\z/m

    attr_reader :path, :front_matter, :prompt_body

    def initialize(path)
      @path = File.expand_path(path)
    end

    def load!
      raise WorkflowError, "Workflow file not found: #{@path}" unless File.exist?(@path)

      content = File.read(@path)
      parse(content)
      self
    end

    def reload!
      load!
    end

    private

    def parse(content)
      match = content.match(FRONT_MATTER_PATTERN)
      if match
        @front_matter = YAML.safe_load(match[1], permitted_classes: [Symbol]) || {}
        @prompt_body = match[2].strip
      else
        @front_matter = {}
        @prompt_body = content.strip
      end
    rescue YAML::SyntaxError => e
      raise WorkflowError, "Invalid YAML front matter: #{e.message}"
    end
  end

  class WorkflowError < StandardError; end
end
