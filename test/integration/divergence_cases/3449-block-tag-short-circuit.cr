describe "divergence corpus" do
  it "replays 3449-block-tag-short-circuit" do
    expected, actual, report = divergence_transcripts(3449, "block-tag-short-circuit")
    assert_equal(expected, actual, report)
  end
end
