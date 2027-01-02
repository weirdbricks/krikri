describe "divergence corpus" do
  it "replays 3995-slice-none-bounds" do
    expected, actual, report = divergence_transcripts(3995, "slice-none-bounds")
    assert_equal(expected, actual, report)
  end
end
