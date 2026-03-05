module Symphony
  RunAttempt = Struct.new(
    :issue_id,
    :issue_identifier,
    :attempt,
    :workspace_path,
    :started_at,
    :status,
    :error,
    keyword_init: true
  ) do
    STATUSES = %w[
      PreparingWorkspace BuildingPrompt LaunchingAgentProcess
      InitializingSession StreamingTurn Finishing
      Succeeded Failed TimedOut Stalled CanceledByReconciliation
    ].freeze

    TERMINAL_STATUSES = %w[Succeeded Failed TimedOut Stalled CanceledByReconciliation].freeze

    def terminal?
      TERMINAL_STATUSES.include?(status)
    end
  end
end
