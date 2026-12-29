describe "divergence corpus" do
  it "replays 3616-templated-tags" do
    expected, actual, report = divergence_transcripts(3616, "templated-tags")
    assert_equal(expected, actual, report)
  end
end
