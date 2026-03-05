module Symphony
  LiveSession = Struct.new(
    :session_id,
    :thread_id,
    :turn_id,
    :agent_pid,
    :last_agent_event,
    :last_agent_timestamp,
    :last_agent_message,
    :agent_input_tokens,
    :agent_output_tokens,
    :agent_total_tokens,
    :last_reported_input_tokens,
    :last_reported_output_tokens,
    :last_reported_total_tokens,
    :turn_count,
    keyword_init: true
  ) do
    def initialize(**kwargs)
      super
      self.agent_input_tokens ||= 0
      self.agent_output_tokens ||= 0
      self.agent_total_tokens ||= 0
      self.last_reported_input_tokens ||= 0
      self.last_reported_output_tokens ||= 0
      self.last_reported_total_tokens ||= 0
      self.turn_count ||= 0
    end

    def update_tokens(input_tokens:, output_tokens:, total_tokens:)
      input_delta = [input_tokens - last_reported_input_tokens, 0].max
      output_delta = [output_tokens - last_reported_output_tokens, 0].max
      total_delta = [total_tokens - last_reported_total_tokens, 0].max

      self.agent_input_tokens += input_delta
      self.agent_output_tokens += output_delta
      self.agent_total_tokens += total_delta

      self.last_reported_input_tokens = input_tokens
      self.last_reported_output_tokens = output_tokens
      self.last_reported_total_tokens = total_tokens
    end
  end
end
