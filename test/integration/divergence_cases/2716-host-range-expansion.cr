describe "divergence corpus" do
  it "replays 2716-host-range-expansion" do
    expected, actual, report = divergence_transcripts(2716, "host-range-expansion")
    assert_equal(expected, actual, report)
  end
end
