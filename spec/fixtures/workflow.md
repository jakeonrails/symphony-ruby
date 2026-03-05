---
tracker:
  kind: linear
  api_key: $LINEAR_API_KEY
  project_slug: my-project
  active_states: "Todo, In Progress"
  terminal_states: "Closed, Cancelled, Done"
polling:
  interval_ms: 30000
workspace:
  root: ~/symphony_workspaces
agent:
  max_concurrent_agents: 5
  max_turns: 10
claude:
  command: "claude"
---
You are an expert software engineer working on issue {{ issue.identifier }}: {{ issue.title }}.

{{ issue.description }}

{% if attempt %}
This is retry attempt {{ attempt }}. The previous attempt failed. Please try a different approach.
{% endif %}
