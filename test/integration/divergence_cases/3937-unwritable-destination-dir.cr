describe "divergence corpus" do
  it "replays 3937-unwritable-destination-dir" do
    expected, actual, report = divergence_transcripts(3937, "unwritable-destination-dir")
    assert_equal(expected, actual, report)
  end
end
