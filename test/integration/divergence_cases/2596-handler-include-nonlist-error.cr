describe "divergence corpus" do
  it "replays 2596-handler-include-nonlist-error" do
    expected, actual, report = divergence_transcripts(2596, "handler-include-nonlist-error")
    assert_equal(expected, actual, report)
  end
end
