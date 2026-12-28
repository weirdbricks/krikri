describe "divergence corpus" do
  it "replays 3613-mixed-text-datetime-text" do
    expected, actual, report = divergence_transcripts(3613, "mixed-text-datetime-text")
    assert_equal(expected, actual, report)
  end
end
