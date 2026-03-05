require "spec_helper"

RSpec.describe Symphony::TemplateRenderer do
  let(:renderer) { described_class.new(strict: true) }
  let(:issue) { build_issue(title: "Fix the bug", identifier: "TEST-42", description: "Something broke") }

  describe "#render" do
    it "renders issue variables" do
      result = renderer.render("Working on {{ issue.identifier }}: {{ issue.title }}", issue: issue)
      expect(result).to eq("Working on TEST-42: Fix the bug")
    end

    it "renders attempt variable" do
      result = renderer.render("Attempt: {{ attempt }}", issue: issue, attempt: 3)
      expect(result).to eq("Attempt: 3")
    end

    it "renders nil attempt as empty" do
      result = renderer.render("Attempt: {{ attempt }}", issue: issue, attempt: nil)
      expect(result).to eq("Attempt: ")
    end

    it "renders issue description" do
      result = renderer.render("Desc: {{ issue.description }}", issue: issue)
      expect(result).to eq("Desc: Something broke")
    end

    it "renders conditionals with attempt" do
      template = '{% if attempt %}Retry #{{ attempt }}{% else %}First run{% endif %}'
      expect(renderer.render(template, issue: issue, attempt: nil)).to eq("First run")
      expect(renderer.render(template, issue: issue, attempt: 2)).to eq("Retry #2")
    end

    it "fails on unknown variables in strict mode" do
      expect {
        renderer.render("{{ unknown_var }}", issue: issue)
      }.to raise_error(Symphony::TemplateError, /Unknown template variable/)
    end

    it "fails on unknown filters in strict mode" do
      expect {
        renderer.render("{{ issue.title | nonexistent_filter }}", issue: issue)
      }.to raise_error(Symphony::TemplateError)
    end

    it "fails on syntax errors" do
      expect {
        renderer.render("{% if %}", issue: issue)
      }.to raise_error(Symphony::TemplateError)
    end

    it "renders labels" do
      issue_with_labels = build_issue(labels: ["bug", "urgent"])
      result = renderer.render("{{ issue.labels | join: ', ' }}", issue: issue_with_labels)
      expect(result).to eq("bug, urgent")
    end
  end
end
