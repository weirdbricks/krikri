describe "divergence corpus" do
  it "replays 3780-post-call-bracket-index" do
    expected, actual, report = divergence_transcripts(3780, "post-call-bracket-index")
    assert_equal(expected, actual, report)
  end
end
