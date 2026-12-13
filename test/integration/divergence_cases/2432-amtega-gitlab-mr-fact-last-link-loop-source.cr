describe "divergence corpus" do
  it "replays 2432-amtega-gitlab-mr-fact-last-link-loop-source" do
    expected, actual, report = divergence_transcripts(2432, "amtega-gitlab-mr-fact-last-link-loop-source")
    assert_equal(expected, actual, report)
  end
end
