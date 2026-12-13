describe "divergence corpus" do
  it "replays 2633-meta-tags-never" do
    expected, actual, report = divergence_transcripts(2633, "meta-tags-never")
    assert_equal(expected, actual, report)
  end
end
