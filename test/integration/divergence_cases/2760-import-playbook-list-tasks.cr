describe "divergence corpus" do
  it "replays 2760-import-playbook-list-tasks" do
    expected, actual, report = divergence_transcripts(2760, "import-playbook-list-tasks")
    assert_equal(expected, actual, report)
  end
end
