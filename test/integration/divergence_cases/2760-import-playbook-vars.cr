describe "divergence corpus" do
  it "replays 2760-import-playbook-vars" do
    expected, actual, report = divergence_transcripts(2760, "import-playbook-vars")
    assert_equal(expected, actual, report)
  end
end
