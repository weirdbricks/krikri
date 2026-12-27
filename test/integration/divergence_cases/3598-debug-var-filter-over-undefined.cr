describe "divergence corpus" do
  it "replays 3598-debug-var-filter-over-undefined" do
    expected, actual, report = divergence_transcripts(3598, "debug-var-filter-over-undefined")
    assert_equal(expected, actual, report)
  end
end
