describe "divergence corpus" do
  it "replays 2901-flow-when-list-origin" do
    expected, actual, report = divergence_transcripts(2901, "flow-when-list-origin")
    assert_equal(expected, actual, report)
  end
end
