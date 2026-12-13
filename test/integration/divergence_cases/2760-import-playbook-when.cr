describe "divergence corpus" do
  it "replays 2760-import-playbook-when" do
    expected, actual, report = divergence_transcripts(2760, "import-playbook-when")
    assert_equal(expected, actual, report)
  end
end
