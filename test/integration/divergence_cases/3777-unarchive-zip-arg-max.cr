describe "divergence corpus" do
  it "replays 3777-unarchive-zip-arg-max" do
    expected, actual, report = divergence_transcripts(3777, "unarchive-zip-arg-max")
    assert_equal(expected, actual, report)
  end
end
