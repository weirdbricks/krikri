describe "divergence corpus" do
  it "replays 3601-bad-indexes-and-slices" do
    expected, actual, report = divergence_transcripts(3601, "bad-indexes-and-slices")
    assert_equal(expected, actual, report)
  end
end
