describe "divergence corpus" do
  it "replays 2827-copy-local-staging" do
    expected, actual, report = divergence_transcripts(2827, "copy-local-staging")
    assert_equal(expected, actual, report)
  end
end
