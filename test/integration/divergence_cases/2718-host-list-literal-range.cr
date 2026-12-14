describe "divergence corpus" do
  it "replays 2718-host-list-literal-range" do
    expected, actual, report = divergence_transcripts(2718, "host-list-literal-range")
    assert_equal(expected, actual, report)
  end
end
