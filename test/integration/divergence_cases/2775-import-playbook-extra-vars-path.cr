describe "divergence corpus" do
  it "replays 2775-import-playbook-extra-vars-path" do
    expected, actual, report = divergence_transcripts(2775, "import-playbook-extra-vars-path")
    assert_equal(expected, actual, report)
  end
end
