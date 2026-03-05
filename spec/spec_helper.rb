require "webmock/rspec"
require "json"
require "tmpdir"

require_relative "../lib/symphony"

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.filter_run_when_matching :focus
  config.disable_monkey_patching!
  config.order = :random

  # Suppress logging during tests
  config.before(:suite) do
    Symphony::Logging.logger.level = Logger::FATAL
  end
end

# Helper to create a temporary workflow file
def create_workflow(front_matter: {}, body: "")
  content = "---\n#{YAML.dump(front_matter)}---\n#{body}"
  path = File.join(Dir.tmpdir, "test_workflow_#{rand(100_000)}.md")
  File.write(path, content)
  path
end

def build_config(overrides = {})
  base = {
    "tracker" => {
      "kind" => "linear",
      "api_key" => "test-key",
      "project_slug" => "test-project"
    }
  }
  Symphony::Config.new(deep_merge_hash(base, overrides))
end

def deep_merge_hash(base, override)
  base.each_with_object(override.dup) do |(k, v), result|
    if v.is_a?(Hash) && result[k].is_a?(Hash)
      result[k] = deep_merge_hash(v, result[k])
    else
      result[k] = result.key?(k) ? result[k] : v
    end
  end
end

def build_issue(overrides = {})
  defaults = {
    id: "issue-1",
    identifier: "TEST-1",
    title: "Test issue",
    description: "A test issue",
    priority: 1,
    state: "Todo",
    labels: [],
    blocked_by: [],
    created_at: Time.now,
    updated_at: Time.now
  }
  Symphony::Issue.new(**defaults.merge(overrides))
end
