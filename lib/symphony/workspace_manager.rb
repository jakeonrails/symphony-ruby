require "fileutils"

module Symphony
  class WorkspaceManager
    attr_reader :root

    def initialize(config)
      @root = File.expand_path(config.workspace["root"])
    end

    def workspace_key(identifier)
      identifier.to_s.gsub(/[^A-Za-z0-9._\-]/, "_")
    end

    def workspace_path(identifier)
      key = workspace_key(identifier)
      path = File.join(@root, key)
      validate_containment!(path)
      path
    end

    def ensure_workspace(identifier)
      path = workspace_path(identifier)
      created_now = false

      unless Dir.exist?(path)
        FileUtils.mkdir_p(path)
        created_now = true
      end

      { path: path, workspace_key: workspace_key(identifier), created_now: created_now }
    end

    def remove_workspace(identifier)
      path = workspace_path(identifier)
      return unless Dir.exist?(path)

      FileUtils.rm_rf(path)
    end

    def validate_cwd!(workspace_path)
      normalized_ws = File.expand_path(workspace_path)
      normalized_root = File.expand_path(@root)
      unless normalized_ws.start_with?(normalized_root + "/") || normalized_ws == normalized_root
        raise WorkspaceError, "Workspace path #{workspace_path} is outside root #{@root}"
      end
      true
    end

    def ensure_root!
      FileUtils.mkdir_p(@root) unless Dir.exist?(@root)
    end

    private

    def validate_containment!(path)
      # Both must be normalized to absolute paths
      abs_path = File.expand_path(path)
      abs_root = File.expand_path(@root)
      unless abs_path.start_with?(abs_root + "/") || abs_path == abs_root
        raise WorkspaceError, "Path #{path} escapes workspace root #{@root}"
      end
    end
  end

  class WorkspaceError < StandardError; end
end
