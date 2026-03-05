require "thread"

module Symphony
  class Orchestrator
    attr_reader :running, :claimed, :retry_attempts, :completed, :agent_totals, :agent_rate_limits

    def initialize(config:, tracker:, workspace_manager:, hook_runner:, template_renderer:, prompt_template:, linear_tool: nil)
      @config = config
      @tracker = tracker
      @workspace_manager = workspace_manager
      @hook_runner = hook_runner
      @template_renderer = template_renderer
      @prompt_template = prompt_template
      @linear_tool = linear_tool

      @running = {}       # issue_id -> { issue:, session:, runner:, thread:, attempt: }
      @claimed = Set.new  # issue_ids
      @retry_attempts = {} # issue_id -> RetryEntry
      @completed = Set.new
      @agent_totals = { input_tokens: 0, output_tokens: 0, total_tokens: 0, seconds_running: 0.0 }
      @agent_rate_limits = nil

      @mutex = Mutex.new
      @result_queue = Queue.new
      @shutdown = false
      @refresh_requested = false
      @started_at = nil
    end

    def poll_interval_ms
      @config.polling["interval_ms"]
    end

    def max_concurrent_agents
      @config.agent["max_concurrent_agents"]
    end

    def reload_config!(config, prompt_template)
      @mutex.synchronize do
        @config = config
        @prompt_template = prompt_template
      end
      Logging.info("Configuration reloaded")
    end

    def request_refresh!
      @refresh_requested = true
    end

    def shutdown!
      @shutdown = true
    end

    def run!
      @started_at = Time.now
      startup_terminal_cleanup
      Logging.info("Orchestrator started", max_concurrent: max_concurrent_agents, poll_interval_ms: poll_interval_ms)

      loop do
        break if @shutdown

        tick
        drain_results

        sleep_interval = poll_interval_ms / 1000.0
        slept = 0.0
        while slept < sleep_interval && !@shutdown && !@refresh_requested
          sleep 0.5
          slept += 0.5
          drain_results
        end

        @refresh_requested = false
      end

      graceful_shutdown
    end

    def state_snapshot
      @mutex.synchronize do
        running_list = @running.map do |issue_id, entry|
          session = entry[:session]
          {
            issue_id: issue_id,
            issue_identifier: entry[:issue].identifier,
            state: entry[:issue].state,
            session_id: session&.session_id,
            turn_count: session&.turn_count || 0,
            last_event: session&.last_agent_event,
            last_message: session&.last_agent_message || "",
            started_at: entry[:started_at]&.utc&.iso8601,
            last_event_at: session&.last_agent_timestamp&.utc&.iso8601,
            tokens: {
              input_tokens: session&.agent_input_tokens || 0,
              output_tokens: session&.agent_output_tokens || 0,
              total_tokens: session&.agent_total_tokens || 0
            }
          }
        end

        retrying_list = @retry_attempts.map do |issue_id, entry|
          {
            issue_id: issue_id,
            issue_identifier: entry.identifier,
            attempt: entry.attempt,
            due_at: Time.at(entry.due_at_ms / 1000.0).utc.iso8601,
            error: entry.error
          }
        end

        {
          generated_at: Time.now.utc.iso8601,
          counts: { running: @running.size, retrying: @retry_attempts.size },
          running: running_list,
          retrying: retrying_list,
          agent_totals: @agent_totals.dup,
          rate_limits: @agent_rate_limits
        }
      end
    end

    def issue_details(identifier)
      @mutex.synchronize do
        entry = @running.values.find { |e| e[:issue].identifier == identifier }
        retry_entry = @retry_attempts.values.find { |e| e.identifier == identifier }

        return nil unless entry || retry_entry

        issue = entry&.dig(:issue) || Issue.new(identifier: identifier)
        session = entry&.dig(:session)

        {
          issue_identifier: identifier,
          issue_id: issue.id,
          status: entry ? "running" : "retrying",
          workspace: { path: @workspace_manager.workspace_path(identifier) },
          attempts: {
            restart_count: (retry_entry&.attempt || 1) - 1,
            current_retry_attempt: retry_entry&.attempt
          },
          running: entry ? {
            session_id: session&.session_id,
            turn_count: session&.turn_count || 0,
            last_event: session&.last_agent_event,
            started_at: entry[:started_at]&.utc&.iso8601
          } : nil,
          retry: retry_entry ? {
            attempt: retry_entry.attempt,
            due_at: Time.at(retry_entry.due_at_ms / 1000.0).utc.iso8601,
            error: retry_entry.error
          } : nil,
          last_error: retry_entry&.error || entry&.dig(:error)
        }
      end
    end

    private

    def tick
      reconcile_running
      candidates = fetch_candidates
      return unless candidates

      dispatch(candidates)
    end

    def startup_terminal_cleanup
      Logging.info("Running startup terminal cleanup")
      terminal_issues = @tracker.fetch_issues_by_states(@config.terminal_states)
      terminal_issues.each do |issue|
        key = @workspace_manager.workspace_key(issue.identifier)
        path = File.join(@workspace_manager.root, key)
        if Dir.exist?(path)
          @hook_runner.run(:before_remove, workspace_path: path) rescue nil
          @workspace_manager.remove_workspace(issue.identifier)
          Logging.info("Cleaned up terminal workspace", identifier: issue.identifier)
        end
      end
    rescue Tracker::TrackerError => e
      Logging.warn("Startup cleanup failed, continuing", error: e.message)
    end

    def reconcile_running
      return if @running.empty?

      # Part A: Stall detection
      stall_timeout_ms = @config.agent["stall_timeout_ms"]
      if stall_timeout_ms && stall_timeout_ms > 0
        @mutex.synchronize do
          @running.each do |issue_id, entry|
            session = entry[:session]
            ref_time = session&.last_agent_timestamp || entry[:started_at] || Time.now
            elapsed_ms = ((Time.now - ref_time) * 1000).to_i

            if elapsed_ms > stall_timeout_ms
              Logging.warn("Stall detected", issue_id: issue_id, elapsed_ms: elapsed_ms)
              terminate_worker(issue_id, "Stalled")
              queue_retry(entry[:issue], entry[:attempt] || 1, "stall_timeout")
            end
          end
        end
      end

      # Part B: Tracker state refresh
      begin
        issue_ids = @mutex.synchronize { @running.keys.dup }
        return if issue_ids.empty?

        states = @tracker.fetch_issue_states_by_ids(issue_ids)

        @mutex.synchronize do
          issue_ids.each do |issue_id|
            next unless @running.key?(issue_id)

            state_info = states[issue_id]
            next unless state_info # fetch failure for this ID, keep running

            current_state = state_info[:state]

            if @config.terminal_states.map { |s| s.strip.downcase }.include?(current_state&.strip&.downcase)
              Logging.info("Issue reached terminal state", issue_id: issue_id, state: current_state)
              terminate_worker(issue_id, "CanceledByReconciliation")
              @workspace_manager.remove_workspace(@running[issue_id]&.dig(:issue)&.identifier || issue_id) rescue nil
              cleanup_claim(issue_id)
            elsif @config.active_states.map { |s| s.strip.downcase }.include?(current_state&.strip&.downcase)
              @running[issue_id][:issue].state = current_state if @running[issue_id]
            else
              Logging.info("Issue in non-active non-terminal state", issue_id: issue_id, state: current_state)
              terminate_worker(issue_id, "CanceledByReconciliation")
              cleanup_claim(issue_id)
            end
          end
        end
      rescue Tracker::TrackerError => e
        Logging.warn("State refresh failed, keeping workers", error: e.message)
      end
    end

    def fetch_candidates
      @tracker.fetch_candidate_issues
    rescue Tracker::TrackerError => e
      Logging.warn("Candidate fetch failed, skipping dispatch", error: e.message)
      nil
    end

    def dispatch(candidates)
      # Sort: priority asc (nil last), then created_at asc, then identifier asc
      sorted = candidates.sort_by do |issue|
        [
          issue.priority || Float::INFINITY,
          issue.created_at || Time.new(9999),
          issue.identifier.to_s
        ]
      end

      @mutex.synchronize do
        sorted.each do |issue|
          break unless available_slots > 0
          next unless eligible?(issue)

          claim_and_dispatch(issue)
        end
      end
    end

    def eligible?(issue)
      return false unless issue.valid?
      return false if @claimed.include?(issue.id)

      state_normalized = issue.state.to_s.strip.downcase
      return false unless @config.active_states.any? { |s| s.strip.downcase == state_normalized }
      return false if @config.terminal_states.any? { |s| s.strip.downcase == state_normalized }

      # Todo blocker check
      if state_normalized == "todo"
        return false if issue.blocked_by.any? do |b|
          !@config.terminal_states.any? { |ts| ts.strip.downcase == b.state.to_s.strip.downcase }
        end
      end

      # Per-state concurrency check
      per_state = @config.max_concurrent_agents_by_state
      if per_state.key?(state_normalized)
        current_count = @running.count { |_, e| e[:issue].state.to_s.strip.downcase == state_normalized }
        return false if current_count >= per_state[state_normalized]
      end

      true
    end

    def available_slots
      [max_concurrent_agents - @running.size, 0].max
    end

    def claim_and_dispatch(issue, attempt: nil)
      @claimed.add(issue.id)

      worker_thread = Thread.new do
        run_worker(issue, attempt: attempt)
      end

      @running[issue.id] = {
        issue: issue,
        session: nil,
        runner: nil,
        thread: worker_thread,
        attempt: attempt,
        started_at: Time.now,
        error: nil
      }
    end

    def run_worker(issue, attempt: nil)
      return if @shutdown

      started_at = Time.now
      run_attempt = RunAttempt.new(
        issue_id: issue.id,
        issue_identifier: issue.identifier,
        attempt: attempt,
        started_at: started_at,
        status: "PreparingWorkspace"
      )

      Logging.info("Starting worker",
        issue_id: issue.id,
        identifier: issue.identifier,
        attempt: attempt)

      # 1. Prepare workspace
      ws = @workspace_manager.ensure_workspace(issue.identifier)
      run_attempt.workspace_path = ws[:path]

      if ws[:created_now]
        @hook_runner.run(:after_create, workspace_path: ws[:path])
      end

      @hook_runner.run(:before_run, workspace_path: ws[:path])

      # 2. Build prompt
      run_attempt.status = "BuildingPrompt"
      prompt = @template_renderer.render(@prompt_template, issue: issue, attempt: attempt)
      prompt = "You are working on an issue from Linear." if prompt.strip.empty?

      # 3. Launch agent
      run_attempt.status = "LaunchingAgentProcess"
      config = @mutex.synchronize { @config }
      runner = create_runner(config)

      # 4. Initialize session
      run_attempt.status = "InitializingSession"
      result = runner.start_session(
        workspace_path: ws[:path],
        prompt: prompt,
        issue: issue,
        config: config
      )
      session = result[:session]

      @mutex.synchronize do
        if @running[issue.id]
          @running[issue.id][:session] = session
          @running[issue.id][:runner] = runner
        end
      end

      # 5. Stream turns
      run_attempt.status = "StreamingTurn"
      max_turns = config.agent["max_turns"]
      turns_completed = 0

      loop do
        turn_result = runner.stream_turn do |msg|
          @mutex.synchronize do
            if @running[issue.id] && @running[issue.id][:session]
              s = @running[issue.id][:session]
              s.last_agent_event = msg["type"]
              s.last_agent_timestamp = Time.now
              s.last_agent_message = msg.dig("params", "message") || msg.dig("params", "text") || ""

              # Token accounting
              tokens = msg.dig("params", "usage") || msg.dig("params", "tokenUsage")
              if tokens
                s.update_tokens(
                  input_tokens: tokens["inputTokens"] || tokens["input_tokens"] || 0,
                  output_tokens: tokens["outputTokens"] || tokens["output_tokens"] || 0,
                  total_tokens: tokens["totalTokens"] || tokens["total_tokens"] || 0
                )
              end
            end
          end
        end

        turns_completed += 1

        case turn_result[:status]
        when :completed
          if turns_completed < max_turns && runner.alive?
            # Continuation turn
            @mutex.synchronize do
              @running[issue.id][:session].turn_count += 1 if @running[issue.id]
            end
            runner.send_continuation(
              thread_id: session.thread_id,
              prompt: "Continue working on the issue.",
              workspace_path: ws[:path],
              issue: issue
            )
          else
            break
          end
        when :failed, :cancelled, :timed_out, :input_required
          run_attempt.status = status_from_turn(turn_result[:status])
          run_attempt.error = turn_result[:error]
          break
        else
          break
        end
      end

      # 6. Finish
      run_attempt.status = "Finishing"
      runner.stop

      elapsed = Time.now - started_at
      @mutex.synchronize do
        @agent_totals[:seconds_running] += elapsed
        if session
          @agent_totals[:input_tokens] += session.agent_input_tokens
          @agent_totals[:output_tokens] += session.agent_output_tokens
          @agent_totals[:total_tokens] += session.agent_total_tokens
        end
      end

      @hook_runner.run(:after_run, workspace_path: ws[:path]) rescue nil

      run_attempt.status = "Succeeded" unless run_attempt.terminal?
      @result_queue.push({ issue_id: issue.id, issue: issue, attempt: attempt, status: run_attempt.status, error: run_attempt.error })

    rescue HookError, WorkspaceError, TemplateError => e
      Logging.error("Worker failed", issue_id: issue.id, error: e.message)
      @result_queue.push({ issue_id: issue.id, issue: issue, attempt: attempt, status: "Failed", error: e.message })
    rescue AgentRunner::AgentError => e
      Logging.error("Agent error", issue_id: issue.id, error: e.message, code: e.code)
      @result_queue.push({ issue_id: issue.id, issue: issue, attempt: attempt, status: "Failed", error: e.code })
    rescue => e
      Logging.error("Worker unexpected error", issue_id: issue.id, error: e.message)
      @result_queue.push({ issue_id: issue.id, issue: issue, attempt: attempt, status: "Failed", error: e.message })
    end

    def drain_results
      while !@result_queue.empty?
        result = @result_queue.pop(true) rescue break

        @mutex.synchronize do
          issue_id = result[:issue_id]
          @running.delete(issue_id)

          next if @shutdown

          if result[:status] == "Succeeded"
            # Normal continuation retry with fixed 1s delay
            queue_retry(result[:issue], 1, nil, delay_ms: 1_000)
          else
            # Failure-driven retry with exponential backoff
            attempt = (result[:attempt] || 0) + 1
            queue_retry(result[:issue], attempt, result[:error])
          end
        end
      end
    end

    def queue_retry(issue, attempt, error, delay_ms: nil)
      return if @shutdown

      unless delay_ms
        max_backoff = @config.agent["max_retry_backoff_ms"]
        delay_ms = [10_000 * (2 ** [attempt - 1, 20].min), max_backoff].min
      end

      due_at_ms = (Time.now.to_f * 1000).to_i + delay_ms

      entry = RetryEntry.new(
        issue_id: issue.id,
        identifier: issue.identifier,
        attempt: attempt,
        due_at_ms: due_at_ms,
        error: error
      )

      # Schedule retry timer — sleep in small increments so we can check @shutdown
      timer_thread = Thread.new do
        remaining = delay_ms / 1000.0
        while remaining > 0 && !@shutdown
          sleep_step = [remaining, 0.5].min
          sleep(sleep_step)
          remaining -= sleep_step
        end
        handle_retry(issue.id) unless @shutdown
      end

      entry.timer_handle = timer_thread
      @retry_attempts[issue.id] = entry

      Logging.info("Queued retry",
        issue_id: issue.id,
        identifier: issue.identifier,
        attempt: attempt,
        delay_ms: delay_ms,
        error: error)
    end

    def handle_retry(issue_id)
      return if @shutdown

      @mutex.synchronize do
        entry = @retry_attempts.delete(issue_id)
        return unless entry

        begin
          candidates = @tracker.fetch_candidate_issues
          issue = candidates.find { |c| c.id == issue_id }

          if issue.nil?
            Logging.info("Retry: issue no longer a candidate, releasing", issue_id: issue_id)
            cleanup_claim(issue_id)
            return
          end

          state_normalized = issue.state.to_s.strip.downcase
          unless @config.active_states.any? { |s| s.strip.downcase == state_normalized }
            Logging.info("Retry: issue no longer active, releasing", issue_id: issue_id)
            cleanup_claim(issue_id)
            return
          end

          if available_slots > 0
            claim_and_dispatch(issue, attempt: entry.attempt)
          else
            # Requeue with slot exhaustion error
            queue_retry(issue, entry.attempt, "no available orchestrator slots")
          end
        rescue Tracker::TrackerError => e
          Logging.warn("Retry fetch failed, requeuing", issue_id: issue_id, error: e.message)
          queue_retry(Issue.new(id: issue_id, identifier: entry.identifier), entry.attempt, e.message)
        end
      end
    end

    def terminate_worker(issue_id, status)
      entry = @running[issue_id]
      return unless entry

      entry[:runner]&.stop rescue nil
      entry[:thread]&.kill rescue nil
      @running.delete(issue_id)
    end

    def cleanup_claim(issue_id)
      @claimed.delete(issue_id)
      @retry_attempts.delete(issue_id)
    end

    def create_runner(config)
      runner = config.agent["runner"] || "claude"
      case runner.to_s.downcase
      when "codex"
        AgentRunner::Codex.new(config)
      else
        AgentRunner::Claude.new(config)
      end
    end

    def status_from_turn(status)
      case status
      when :failed then "Failed"
      when :cancelled then "Failed"
      when :timed_out then "TimedOut"
      when :input_required then "Failed"
      else "Failed"
      end
    end

    def graceful_shutdown
      Logging.info("Graceful shutdown initiated")

      threads_to_join = []

      @mutex.synchronize do
        # Kill retry timer threads first so they don't spawn new workers
        @retry_attempts.each do |issue_id, entry|
          threads_to_join << entry.timer_handle if entry.timer_handle
          entry.timer_handle&.kill rescue nil
        end
        @retry_attempts.clear

        # Stop running workers
        @running.each do |issue_id, entry|
          Logging.info("Stopping worker", issue_id: issue_id)
          entry[:runner]&.stop rescue nil
          threads_to_join << entry[:thread] if entry[:thread]
        end

        @running.clear
        @claimed.clear
      end

      # Join threads outside the mutex so they can finish cleanly
      threads_to_join.each do |t|
        t.join(5) rescue nil
      end

      Logging.info("Shutdown complete")
    end
  end
end
