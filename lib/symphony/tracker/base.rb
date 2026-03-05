module Symphony
  module Tracker
    class Base
      def fetch_candidate_issues
        raise NotImplementedError
      end

      def fetch_issue_states_by_ids(issue_ids)
        raise NotImplementedError
      end

      def fetch_issues_by_states(state_names)
        raise NotImplementedError
      end
    end
  end
end
