describe "divergence corpus" do
  it "replays 3189-raw-freeform-finalization" do
    expected, actual, report = divergence_transcripts(3189, "raw-freeform-finalization")
    assert_equal(expected, actual, report)
  end
end
