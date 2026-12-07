describe "divergence corpus" do
  it "replays 2428-davidalger-repo-ius-block-scalar-name-origin" do
    expected, actual, report = divergence_transcripts(2428, "davidalger-repo-ius-block-scalar-name-origin")
    assert_equal(expected, actual, report)
  end
end
