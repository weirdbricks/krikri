describe "divergence corpus" do
  it "replays 3403-mount-validation-and-errors" do
    expected, actual, report = divergence_transcripts(3403, "mount-validation-and-errors")
    assert_equal(expected, actual, report)
  end
end
