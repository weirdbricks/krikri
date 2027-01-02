describe "divergence corpus" do
  it "replays 3987-empty-delimiter-raw-blocks" do
    expected, actual, report = divergence_transcripts(3987, "empty-delimiter-raw-blocks")
    assert_equal(expected, actual, report)
  end
end
