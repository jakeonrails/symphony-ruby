module Symphony
  RetryEntry = Struct.new(
    :issue_id,
    :identifier,
    :attempt,
    :due_at_ms,
    :timer_handle,
    :error,
    keyword_init: true
  )
end
