describe "divergence corpus" do
  it "replays 2633-meta-unrendered-action" do
    expected, actual, report = divergence_transcripts(2633, "meta-unrendered-action")
    assert_equal(expected, actual, report)
  end
end
