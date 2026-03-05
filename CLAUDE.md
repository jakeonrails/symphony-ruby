# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Symphony Ruby is a daemon that polls Linear for issues, creates isolated workspaces, and runs coding agents (Claude Code or OpenAI Codex) against them. It implements the [Symphony spec](https://github.com/openai/symphony/blob/main/SPEC.md).

## Commands

```bash
# Install dependencies
bundle install

# Run all tests
bundle exec rspec

# Run a single test file
bundle exec rspec spec/symphony/config_spec.rb

# Run a single test by line number
bundle exec rspec spec/symphony/config_spec.rb:42

# Run the daemon
bin/symphony                          # uses ./WORKFLOW.md
bin/symphony path/to/WORKFLOW.md      # explicit workflow
bin/symphony --port 4567 WORKFLOW.md  # with HTTP dashboard
```

## Architecture

The system is a poll-dispatch-retry loop with concurrent agent workers:

1. **CLI** (`lib/symphony/cli.rb`) - Entry point. Parses args, wires up components, starts the orchestrator and optional HTTP server.

2. **WorkflowLoader** (`lib/symphony/workflow_loader.rb`) - Parses `WORKFLOW.md` files: YAML front matter becomes config, the markdown body becomes a Liquid prompt template.

3. **Config** (`lib/symphony/config.rb`) - Merges YAML front matter over hardcoded defaults. Supports `$ENV_VAR` syntax for values, `~` expansion for paths, and per-state concurrency limits via `agent.max_concurrent_agents_by_state`.

4. **Orchestrator** (`lib/symphony/orchestrator.rb`) - Core loop: `tick` -> `reconcile_running` (stall detection + tracker state refresh) -> `fetch_candidates` -> `dispatch` (priority-sorted, with eligibility checks including blocker awareness). Workers run in threads; results flow back via `@result_queue`. Failed runs get exponential-backoff retries; successful runs get a 1s re-check retry.

5. **Tracker::Linear** (`lib/symphony/tracker/linear.rb`) - Linear GraphQL client. Base class defines the interface: `fetch_candidate_issues`, `fetch_issue_states_by_ids`, `fetch_issues_by_states`.

6. **AgentRunner::Claude / Codex** (`lib/symphony/agent_runner/`) - Both use `AppServerClient`, which manages a subprocess via `Open3.popen3` and communicates over JSON-RPC-style stdin/stdout protocol. The flow: `initialize` handshake -> `thread/start` -> `turn/start` -> stream events until `turn/completed` or failure. Auto-approves `turn/requiresApproval` events.

7. **WorkspaceManager** (`lib/symphony/workspace_manager.rb`) - Creates per-issue directories under a configurable root. Hooks (`after_create`, `before_run`, `after_run`, `before_remove`) run shell commands in the workspace context.

8. **TemplateRenderer** (`lib/symphony/template_renderer.rb`) - Renders the prompt body using Liquid templates with issue data.

9. **HTTP::Server** (`lib/symphony/http/server.rb`) - Optional Sinatra dashboard exposing orchestrator state.

## Key Patterns

- **WORKFLOW.md format**: YAML front matter (between `---` fences) for config + Liquid markdown body for the agent prompt template. Variables: `{{ issue.identifier }}`, `{{ issue.title }}`, `{{ issue.description }}`, `{{ issue.labels }}`, `{{ attempt }}`.
- **Thread safety**: Orchestrator uses a `@mutex` for shared state and a `Queue` for worker results.
- **Testing**: Uses RSpec with WebMock. `spec_helper.rb` provides `build_config`, `build_issue`, and `create_workflow` helpers. Logging is suppressed (FATAL level) during tests.
- **Error hierarchy**: `ConfigError`, `WorkflowError`, `WorkspaceError`, `HookError`, `TemplateError`, `AgentRunner::AgentError`, `Tracker::TrackerError`.
