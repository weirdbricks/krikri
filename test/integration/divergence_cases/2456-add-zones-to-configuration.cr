describe "divergence corpus" do
  it "replays 2456-add-zones-to-configuration" do
    expected, actual, report = divergence_transcripts(2456, "add-zones-to-configuration")
    assert_equal(expected, actual, report)
  end
end
