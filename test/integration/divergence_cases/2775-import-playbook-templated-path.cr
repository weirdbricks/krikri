describe "divergence corpus" do
  it "replays 2775-import-playbook-templated-path" do
    expected, actual, report = divergence_transcripts(2775, "import-playbook-templated-path")
    assert_equal(expected, actual, report)
  end
end
