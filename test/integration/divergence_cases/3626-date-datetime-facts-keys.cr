describe "divergence corpus" do
  it "replays 3626-date-datetime-facts-keys" do
    expected, actual, report = divergence_transcripts(3626, "date-datetime-facts-keys")
    assert_equal(expected, actual, report)
  end
end
