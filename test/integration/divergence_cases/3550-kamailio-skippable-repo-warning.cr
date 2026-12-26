describe "divergence corpus" do
  it "replays 3550-kamailio-skippable-repo-warning" do
    expected, actual, report = divergence_transcripts(3550, "kamailio-skippable-repo-warning")
    assert_equal(expected, actual, report)
  end
end
