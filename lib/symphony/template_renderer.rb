require "liquid"

module Symphony
  class TemplateRenderer
    def initialize(strict: true)
      @strict = strict
    end

    def render(template_string, issue:, attempt: nil)
      template = Liquid::Template.parse(template_string, error_mode: :strict)

      variables = {
        "issue" => issue_to_hash(issue),
        "attempt" => attempt
      }

      result = if @strict
                 template.render!(variables, strict_variables: true, strict_filters: true)
               else
                 template.render(variables)
               end

      result
    rescue Liquid::SyntaxError => e
      raise TemplateError, "Template syntax error: #{e.message}"
    rescue Liquid::UndefinedVariable => e
      raise TemplateError, "Unknown template variable: #{e.message}"
    rescue Liquid::UndefinedFilter => e
      raise TemplateError, "Unknown template filter: #{e.message}"
    rescue Liquid::Error => e
      raise TemplateError, "Template rendering error: #{e.message}"
    end

    private

    def issue_to_hash(issue)
      {
        "id" => issue.id,
        "identifier" => issue.identifier,
        "title" => issue.title,
        "description" => issue.description,
        "priority" => issue.priority,
        "state" => issue.state,
        "branch_name" => issue.branch_name,
        "url" => issue.url,
        "labels" => issue.labels,
        "blocked_by" => (issue.blocked_by || []).map { |b| blocker_to_hash(b) },
        "created_at" => issue.created_at&.to_s,
        "updated_at" => issue.updated_at&.to_s
      }
    end

    def blocker_to_hash(b)
      {
        "id" => b.id,
        "identifier" => b.identifier,
        "state" => b.state
      }
    end
  end

  class TemplateError < StandardError; end
end
