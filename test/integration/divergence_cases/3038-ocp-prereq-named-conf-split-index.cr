describe "divergence corpus" do
  it "replays 3038-ocp-prereq-named-conf-split-index" do
    expected, actual, report = divergence_transcripts(3038, "ocp-prereq-named-conf-split-index")
    assert_equal(expected, actual, report)
  end
end
