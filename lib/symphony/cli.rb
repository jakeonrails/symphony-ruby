require "optparse"

module Symphony
  class CLI
    def initialize(argv)
      @argv = argv.dup
      @port = nil
      @workflow_path = nil
      parse!
    end

    def run
      # 1. Load workflow
      loader = WorkflowLoader.new(@workflow_path)
      loader.load!

      config = Config.new(loader.front_matter)

      # CLI --port overrides server.port
      config.data["server"]["port"] = @port if @port

      # 2. Validate
      config.validate!

      # 3. Setup components
      tracker = Tracker::Linear.new(config)
      workspace_manager = WorkspaceManager.new(config)
      workspace_manager.ensure_root!
      hook_runner = HookRunner.new(config)
      template_renderer = TemplateRenderer.new(strict: true)
      linear_tool = Tools::LinearGraphql.new(config)

      orchestrator = Orchestrator.new(
        config: config,
        tracker: tracker,
        workspace_manager: workspace_manager,
        hook_runner: hook_runner,
        template_renderer: template_renderer,
        prompt_template: loader.prompt_body,
        linear_tool: linear_tool
      )

      # 4. Workflow watcher for dynamic reload
      watcher = WorkflowWatcher.new(@workflow_path) do
        begin
          loader.reload!
          new_config = Config.new(loader.front_matter)
          new_config.data["server"]["port"] = @port if @port
          new_config.validate!
          orchestrator.reload_config!(new_config, loader.prompt_body)
        rescue => e
          Logging.error("Workflow reload failed, keeping last-known-good config", error: e.message)
        end
      end
      watcher.start

      # 5. HTTP server (optional)
      server_thread = nil
      if config.server["port"]
        HTTP::Server.orchestrator = orchestrator
        HTTP::Server.set :port, config.server["port"]
        server_thread = Thread.new do
          HTTP::Server.run!(traps: false)
        end
        Logging.info("HTTP server started", port: config.server["port"])
      end

      # 6. Signal handling (self-pipe trick, à la Sidekiq)
      # Signal traps can only safely do minimal work (no mutexes, no I/O).
      # Write the signal name to a pipe; the main thread reads it safely.
      self_read, self_write = IO.pipe
      setup_signals(self_write)

      # 7. Run orchestrator in background thread
      orchestrator_thread = Thread.new { orchestrator.run! }

      # Main thread: block until a signal arrives
      while IO.select([self_read])
        sig = self_read.gets&.strip
        break unless sig
        Logging.info("Received #{sig}, shutting down gracefully")
        orchestrator.shutdown!
        break
      end

      # Wait for orchestrator to finish graceful shutdown
      orchestrator_thread.join(30)

      # Cleanup
      watcher.stop
      server_thread&.kill

      # Force exit to ensure no stray threads keep the process alive
      exit! 0
    rescue WorkflowError, ConfigError => e
      $stderr.puts "Error: #{e.message}"
      exit 1
    rescue => e
      $stderr.puts "Fatal: #{e.message}"
      $stderr.puts e.backtrace&.first(5)&.join("\n")
      exit 1
    end

    private

    def parse!
      parser = OptionParser.new do |opts|
        opts.banner = "Usage: symphony [options] [WORKFLOW_PATH]"

        opts.on("--port PORT", Integer, "HTTP server port") do |p|
          @port = p
        end

        opts.on("-h", "--help", "Show help") do
          puts opts
          exit 0
        end

        opts.on("-v", "--version", "Show version") do
          puts "symphony #{Symphony::VERSION}"
          exit 0
        end
      end

      parser.parse!(@argv)
      @workflow_path = @argv.first || "./WORKFLOW.md"

      unless File.exist?(@workflow_path)
        if @argv.first
          $stderr.puts "Error: Workflow file not found: #{@workflow_path}"
          exit 1
        else
          $stderr.puts "Error: No WORKFLOW.md found in current directory"
          exit 1
        end
      end
    end

    def setup_signals(self_write)
      %w[INT TERM].each do |sig|
        Signal.trap(sig) do
          self_write.puts(sig)
        end
      end
    end
  end
end
