require "listen"

module Symphony
  class WorkflowWatcher
    def initialize(path, &on_change)
      @path = File.expand_path(path)
      @dir = File.dirname(@path)
      @basename = File.basename(@path)
      @on_change = on_change
      @listener = nil
    end

    def start
      @listener = Listen.to(@dir, only: /\A#{Regexp.escape(@basename)}\z/) do |modified, added, _removed|
        if (modified + added).any? { |f| File.basename(f) == @basename }
          Logging.info("Workflow file changed, reloading", path: @path)
          @on_change.call
        end
      end
      @listener.start
    end

    def stop
      @listener&.stop
    end
  end
end
