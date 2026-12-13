describe "divergence corpus" do
  it "replays 2418-debops-contrib-etckeeper-vcs-user-conditional-origin" do
    expected, actual, report = divergence_transcripts(2418, "debops-contrib-etckeeper-vcs-user-conditional-origin")
    assert_equal(expected, actual, report)
  end
end
