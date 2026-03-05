require "net/http"
require "uri"
require "json"

module Symphony
  module Tracker
    class Linear < Base
      PAGE_SIZE = 50
      NETWORK_TIMEOUT = 30

      ISSUES_QUERY = <<~GRAPHQL
        query($projectSlug: String!, $states: [String!]!, $after: String) {
          issues(
            filter: {
              project: { slugId: { eq: $projectSlug } }
              state: { name: { in: $states } }
            }
            first: #{PAGE_SIZE}
            after: $after
            orderBy: createdAt
          ) {
            pageInfo { hasNextPage endCursor }
            nodes {
              id
              identifier
              title
              description
              priority
              url
              createdAt
              updatedAt
              branchName
              state { name }
              labels { nodes { name } }
              relations(first: 50) {
                nodes {
                  type
                  relatedIssue {
                    id
                    identifier
                    state { name }
                  }
                }
              }
            }
          }
        }
      GRAPHQL

      ISSUES_BY_IDS_QUERY = <<~GRAPHQL
        query($ids: [ID!]!) {
          issues(filter: { id: { in: $ids } }, first: 50) {
            nodes {
              id
              identifier
              state { name }
            }
          }
        }
      GRAPHQL

      def initialize(config)
        @endpoint = config.tracker["endpoint"] || "https://api.linear.app/graphql"
        @api_key = resolve_api_key(config)
        @project_slug = config.tracker["project_slug"]
        @active_states = config.active_states
        @terminal_states = config.terminal_states
      end

      def fetch_candidate_issues
        fetch_issues_with_states(@active_states)
      end

      def fetch_issues_by_states(state_names)
        fetch_issues_with_states(state_names)
      end

      def fetch_issue_states_by_ids(issue_ids)
        return {} if issue_ids.empty?

        data = execute_graphql(ISSUES_BY_IDS_QUERY, { "ids" => issue_ids })
        nodes = data.dig("data", "issues", "nodes") || []

        nodes.each_with_object({}) do |node, map|
          next unless node && node["id"]
          map[node["id"]] = {
            id: node["id"],
            identifier: node["identifier"],
            state: node.dig("state", "name")
          }
        end
      rescue => e
        raise TrackerError.new("linear_api_request", e.message)
      end

      private

      def fetch_issues_with_states(states)
        issues = []
        cursor = nil

        loop do
          variables = {
            "projectSlug" => @project_slug,
            "states" => states,
            "after" => cursor
          }.compact

          data = execute_graphql(ISSUES_QUERY, variables)

          issues_data = data.dig("data", "issues")
          raise TrackerError.new("linear_unknown_payload", "Missing issues in response") unless issues_data

          nodes = issues_data["nodes"] || []
          nodes.each { |n| issues << normalize_issue(n) }

          page_info = issues_data["pageInfo"]
          break unless page_info&.dig("hasNextPage")

          cursor = page_info["endCursor"]
          raise TrackerError.new("linear_missing_end_cursor", "Pagination cursor missing") unless cursor
        end

        issues
      end

      def normalize_issue(node)
        labels = (node.dig("labels", "nodes") || []).map { |l| l["name"].to_s.downcase }

        blocked_by = (node.dig("relations", "nodes") || [])
          .select { |r| r["type"] == "blocks" }
          .map do |r|
            ri = r["relatedIssue"]
            BlockerRef.new(
              id: ri["id"],
              identifier: ri["identifier"],
              state: ri.dig("state", "name")
            )
          end

        priority = node["priority"]
        priority = priority.is_a?(Integer) ? priority : nil

        Issue.new(
          id: node["id"],
          identifier: node["identifier"],
          title: node["title"],
          description: node["description"],
          priority: priority,
          state: node.dig("state", "name"),
          branch_name: node["branchName"],
          url: node["url"],
          labels: labels,
          blocked_by: blocked_by,
          created_at: parse_timestamp(node["createdAt"]),
          updated_at: parse_timestamp(node["updatedAt"])
        )
      end

      def parse_timestamp(val)
        return nil unless val
        Time.parse(val).utc
      rescue ArgumentError
        nil
      end

      def execute_graphql(query, variables = {})
        uri = URI.parse(@endpoint)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = NETWORK_TIMEOUT
        http.read_timeout = NETWORK_TIMEOUT

        request = Net::HTTP::Post.new(uri.path, {
          "Content-Type" => "application/json",
          "Authorization" => @api_key
        })
        request.body = JSON.generate({ query: query, variables: variables })

        response = http.request(request)

        unless response.code.to_i == 200
          raise TrackerError.new("linear_api_status", "HTTP #{response.code}: #{response.body[0..200]}")
        end

        data = JSON.parse(response.body)

        if data["errors"]&.any?
          raise TrackerError.new("linear_graphql_errors", data["errors"].map { |e| e["message"] }.join("; "))
        end

        data
      rescue JSON::ParserError => e
        raise TrackerError.new("linear_unknown_payload", e.message)
      rescue Net::OpenTimeout, Net::ReadTimeout, Errno::ECONNREFUSED => e
        raise TrackerError.new("linear_api_request", e.message)
      end

      def resolve_api_key(config)
        key = config.tracker["api_key"]
        if key.nil? || key.empty?
          ENV["LINEAR_API_KEY"] || ""
        elsif key.start_with?("$")
          ENV.fetch(key[1..]) { "" }
        else
          key
        end
      end
    end

    class TrackerError < StandardError
      attr_reader :code

      def initialize(code, message = nil)
        @code = code
        super(message || code)
      end
    end
  end
end
