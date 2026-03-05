module Symphony
  Issue = Struct.new(
    :id,
    :identifier,
    :title,
    :description,
    :priority,
    :state,
    :branch_name,
    :url,
    :labels,
    :blocked_by,
    :created_at,
    :updated_at,
    keyword_init: true
  ) do
    def valid?
      id && identifier && title && state
    end

    def labels
      self[:labels] || []
    end

    def blocked_by
      self[:blocked_by] || []
    end
  end

  BlockerRef = Struct.new(:id, :identifier, :state, keyword_init: true)
end
