describe "divergence corpus" do
  it "replays 3800-from-json-nesting-depth" do
    expected, actual, report = divergence_transcripts(3800, "from-json-nesting-depth")
    assert_equal(expected, actual, report)
  end
end
