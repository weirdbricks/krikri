describe "divergence corpus" do
  it "replays 2766-to-datetime-default-format" do
    expected, actual, report = divergence_transcripts(2766, "to-datetime-default-format")
    assert_equal(expected, actual, report)
  end
end
