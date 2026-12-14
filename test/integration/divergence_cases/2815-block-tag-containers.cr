describe "divergence corpus" do
  it "replays 2815-block-tag-containers" do
    expected, actual, report = divergence_transcripts(2815, "block-tag-containers")
    assert_equal(expected, actual, report)
  end
end
