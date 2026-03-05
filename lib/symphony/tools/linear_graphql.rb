require "net/http"
require "uri"
require "json"

module Symphony
  module Tools
    class LinearGraphql
      def initialize(config)
        @endpoint = config.tracker["endpoint"] || "https://api.linear.app/graphql"
        @api_key = resolve_api_key(config)
        @enabled = config.tracker["kind"] == "linear" && !@api_key.empty?
      end

      def enabled?
        @enabled
      end

      def tool_definition
        {
          "name" => "linear_graphql",
          "description" => "Execute a GraphQL query or mutation against the Linear API",
          "parameters" => {
            "type" => "object",
            "properties" => {
              "query" => { "type" => "string", "description" => "A single GraphQL query or mutation" },
              "variables" => { "type" => "object", "description" => "Optional GraphQL variables" }
            },
            "required" => ["query"]
          }
        }
      end

      def execute(tool_call_id:, query:, variables: nil)
        return error_result(tool_call_id, "Tool not available") unless @enabled
        return error_result(tool_call_id, "Query is required") if query.nil? || query.strip.empty?

        # Reject multiple operations
        operation_count = query.scan(/\b(query|mutation|subscription)\b/i).size
        if operation_count > 1
          return error_result(tool_call_id, "Only one GraphQL operation per request is supported")
        end

        uri = URI.parse(@endpoint)
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = uri.scheme == "https"
        http.open_timeout = 30
        http.read_timeout = 30

        request = Net::HTTP::Post.new(uri.path, {
          "Content-Type" => "application/json",
          "Authorization" => @api_key
        })

        body = { "query" => query }
        body["variables"] = variables if variables
        request.body = JSON.generate(body)

        response = http.request(request)
        data = JSON.parse(response.body)

        if data["errors"]&.any?
          { "id" => tool_call_id, "result" => { "success" => false, "errors" => data["errors"], "data" => data["data"] } }
        else
          { "id" => tool_call_id, "result" => { "success" => true, "data" => data["data"] } }
        end
      rescue => e
        error_result(tool_call_id, e.message)
      end

      private

      def error_result(id, message)
        { "id" => id, "result" => { "success" => false, "error" => message } }
      end

      def resolve_api_key(config)
        key = config.tracker["api_key"]
        if key.nil? || key.to_s.empty?
          ENV["LINEAR_API_KEY"] || ""
        elsif key.start_with?("$")
          ENV.fetch(key[1..]) { "" }
        else
          key
        end
      end
    end
  end
end
