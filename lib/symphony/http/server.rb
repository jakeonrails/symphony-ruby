require "sinatra/base"
require "json"

module Symphony
  module HTTP
    class Server < Sinatra::Base
      set :bind, "127.0.0.1"
      set :logging, false
      set :show_exceptions, false

      def self.orchestrator=(orch)
        @@orchestrator = orch
      end

      def self.orchestrator
        @@orchestrator
      end

      get "/" do
        content_type :html
        state = @@orchestrator.state_snapshot
        render_dashboard(state)
      end

      get "/api/v1/state" do
        content_type :json
        JSON.generate(@@orchestrator.state_snapshot)
      end

      get "/api/v1/:identifier" do
        content_type :json
        details = @@orchestrator.issue_details(params[:identifier])
        if details
          JSON.generate(details)
        else
          status 404
          JSON.generate({ error: { code: "not_found", message: "Issue not found" } })
        end
      end

      post "/api/v1/refresh" do
        content_type :json
        @@orchestrator.request_refresh!
        JSON.generate({
          queued: true,
          coalesced: false,
          requested_at: Time.now.utc.iso8601,
          operations: ["poll", "reconcile"]
        })
      end

      error 405 do
        content_type :json
        JSON.generate({ error: { code: "method_not_allowed", message: "Method not allowed" } })
      end

      private

      def render_dashboard(state)
        <<~HTML
          <!DOCTYPE html>
          <html>
          <head><title>Symphony Dashboard</title>
          <style>
            body { font-family: system-ui, sans-serif; max-width: 900px; margin: 2rem auto; padding: 0 1rem; }
            h1 { color: #333; }
            .stats { display: flex; gap: 1rem; margin-bottom: 1.5rem; }
            .stat { background: #f0f0f0; padding: 1rem; border-radius: 8px; flex: 1; }
            .stat h3 { margin: 0; color: #666; font-size: 0.9rem; }
            .stat .value { font-size: 1.5rem; font-weight: bold; }
            table { width: 100%; border-collapse: collapse; margin-bottom: 1.5rem; }
            th, td { text-align: left; padding: 0.5rem; border-bottom: 1px solid #eee; }
            th { background: #f8f8f8; font-weight: 600; }
            .empty { color: #999; font-style: italic; }
          </style></head>
          <body>
            <h1>Symphony</h1>
            <p>Generated at #{state[:generated_at]}</p>
            <div class="stats">
              <div class="stat"><h3>Running</h3><div class="value">#{state[:counts][:running]}</div></div>
              <div class="stat"><h3>Retrying</h3><div class="value">#{state[:counts][:retrying]}</div></div>
              <div class="stat"><h3>Total Tokens</h3><div class="value">#{state[:agent_totals][:total_tokens]}</div></div>
              <div class="stat"><h3>Runtime</h3><div class="value">#{state[:agent_totals][:seconds_running].round(1)}s</div></div>
            </div>
            <h2>Running</h2>
            #{render_running_table(state[:running])}
            <h2>Retry Queue</h2>
            #{render_retry_table(state[:retrying])}
          </body></html>
        HTML
      end

      def render_running_table(entries)
        return "<p class='empty'>No running sessions</p>" if entries.empty?
        rows = entries.map do |e|
          "<tr><td>#{h e[:issue_identifier]}</td><td>#{h e[:state]}</td><td>#{e[:turn_count]}</td>" \
          "<td>#{h e[:last_event]}</td><td>#{e[:tokens][:total_tokens]}</td></tr>"
        end.join
        "<table><tr><th>Issue</th><th>State</th><th>Turns</th><th>Last Event</th><th>Tokens</th></tr>#{rows}</table>"
      end

      def render_retry_table(entries)
        return "<p class='empty'>No retries queued</p>" if entries.empty?
        rows = entries.map do |e|
          "<tr><td>#{h e[:issue_identifier]}</td><td>#{e[:attempt]}</td><td>#{h e[:due_at]}</td><td>#{h e[:error]}</td></tr>"
        end.join
        "<table><tr><th>Issue</th><th>Attempt</th><th>Due At</th><th>Error</th></tr>#{rows}</table>"
      end

      def h(text)
        Rack::Utils.escape_html(text.to_s)
      end
    end
  end
end
