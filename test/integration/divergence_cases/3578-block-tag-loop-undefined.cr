describe "divergence corpus" do
  it "replays 3578-block-tag-loop-undefined" do
    expected, actual, report = divergence_transcripts(3578, "block-tag-loop-undefined")
    assert_equal(expected, actual, report)
  end
end
