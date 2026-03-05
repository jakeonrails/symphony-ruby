require "spec_helper"

RSpec.describe Symphony::Tracker::Linear do
  let(:config) { build_config }
  let(:tracker) { described_class.new(config) }
  let(:endpoint) { "https://api.linear.app/graphql" }

  describe "#fetch_candidate_issues" do
    it "fetches and normalizes issues" do
      response_body = {
        "data" => {
          "issues" => {
            "pageInfo" => { "hasNextPage" => false, "endCursor" => nil },
            "nodes" => [
              {
                "id" => "issue-1",
                "identifier" => "MT-1",
                "title" => "Fix bug",
                "description" => "Something broke",
                "priority" => 1,
                "url" => "https://linear.app/mt/issue/MT-1",
                "createdAt" => "2025-01-01T00:00:00Z",
                "updatedAt" => "2025-01-02T00:00:00Z",
                "branchName" => "mt-1-fix-bug",
                "state" => { "name" => "Todo" },
                "labels" => { "nodes" => [{ "name" => "Bug" }, { "name" => "URGENT" }] },
                "relations" => { "nodes" => [] }
              }
            ]
          }
        }
      }

      stub_request(:post, endpoint)
        .to_return(status: 200, body: JSON.generate(response_body))

      issues = tracker.fetch_candidate_issues
      expect(issues.size).to eq(1)

      issue = issues.first
      expect(issue.id).to eq("issue-1")
      expect(issue.identifier).to eq("MT-1")
      expect(issue.title).to eq("Fix bug")
      expect(issue.priority).to eq(1)
      expect(issue.state).to eq("Todo")
      expect(issue.labels).to eq(["bug", "urgent"]) # normalized to lowercase
      expect(issue.branch_name).to eq("mt-1-fix-bug")
    end

    it "handles pagination" do
      page1 = {
        "data" => {
          "issues" => {
            "pageInfo" => { "hasNextPage" => true, "endCursor" => "cursor-1" },
            "nodes" => [
              { "id" => "1", "identifier" => "MT-1", "title" => "First", "priority" => 1,
                "state" => { "name" => "Todo" }, "labels" => { "nodes" => [] },
                "relations" => { "nodes" => [] }, "createdAt" => nil, "updatedAt" => nil }
            ]
          }
        }
      }
      page2 = {
        "data" => {
          "issues" => {
            "pageInfo" => { "hasNextPage" => false },
            "nodes" => [
              { "id" => "2", "identifier" => "MT-2", "title" => "Second", "priority" => 2,
                "state" => { "name" => "Todo" }, "labels" => { "nodes" => [] },
                "relations" => { "nodes" => [] }, "createdAt" => nil, "updatedAt" => nil }
            ]
          }
        }
      }

      stub_request(:post, endpoint)
        .to_return({ status: 200, body: JSON.generate(page1) },
                   { status: 200, body: JSON.generate(page2) })

      issues = tracker.fetch_candidate_issues
      expect(issues.size).to eq(2)
    end

    it "raises TrackerError on HTTP failure" do
      stub_request(:post, endpoint).to_return(status: 500, body: "Internal Server Error")

      expect {
        tracker.fetch_candidate_issues
      }.to raise_error(Symphony::Tracker::TrackerError) { |e| expect(e.code).to eq("linear_api_status") }
    end

    it "raises TrackerError on GraphQL errors" do
      stub_request(:post, endpoint).to_return(
        status: 200,
        body: JSON.generate({ "errors" => [{ "message" => "Something went wrong" }] })
      )

      expect {
        tracker.fetch_candidate_issues
      }.to raise_error(Symphony::Tracker::TrackerError) { |e| expect(e.code).to eq("linear_graphql_errors") }
    end

    it "raises TrackerError on network timeout" do
      stub_request(:post, endpoint).to_timeout

      expect {
        tracker.fetch_candidate_issues
      }.to raise_error(Symphony::Tracker::TrackerError) { |e| expect(e.code).to eq("linear_api_request") }
    end

    it "normalizes blocked_by relations" do
      response_body = {
        "data" => {
          "issues" => {
            "pageInfo" => { "hasNextPage" => false },
            "nodes" => [
              {
                "id" => "issue-1", "identifier" => "MT-1", "title" => "Task",
                "priority" => 1, "state" => { "name" => "Todo" },
                "labels" => { "nodes" => [] },
                "createdAt" => nil, "updatedAt" => nil,
                "relations" => {
                  "nodes" => [
                    {
                      "type" => "blocks",
                      "relatedIssue" => {
                        "id" => "blocker-1", "identifier" => "MT-0",
                        "state" => { "name" => "In Progress" }
                      }
                    },
                    {
                      "type" => "related",
                      "relatedIssue" => {
                        "id" => "related-1", "identifier" => "MT-5",
                        "state" => { "name" => "Todo" }
                      }
                    }
                  ]
                }
              }
            ]
          }
        }
      }

      stub_request(:post, endpoint)
        .to_return(status: 200, body: JSON.generate(response_body))

      issues = tracker.fetch_candidate_issues
      expect(issues.first.blocked_by.size).to eq(1)
      expect(issues.first.blocked_by.first.identifier).to eq("MT-0")
    end
  end

  describe "#fetch_issue_states_by_ids" do
    it "returns state map" do
      response_body = {
        "data" => {
          "issues" => {
            "nodes" => [
              { "id" => "issue-1", "identifier" => "MT-1", "state" => { "name" => "Done" } },
              { "id" => "issue-2", "identifier" => "MT-2", "state" => { "name" => "In Progress" } }
            ]
          }
        }
      }

      stub_request(:post, endpoint)
        .to_return(status: 200, body: JSON.generate(response_body))

      states = tracker.fetch_issue_states_by_ids(["issue-1", "issue-2"])
      expect(states["issue-1"][:state]).to eq("Done")
      expect(states["issue-2"][:state]).to eq("In Progress")
    end

    it "returns empty hash for empty input" do
      expect(tracker.fetch_issue_states_by_ids([])).to eq({})
    end
  end
end
