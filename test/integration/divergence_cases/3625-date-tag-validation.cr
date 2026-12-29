describe "divergence corpus" do
  it "replays 3625-date-tag-validation" do
    expected, actual, report = divergence_transcripts(3625, "date-tag-validation")
    assert_equal(expected, actual, report)
  end
end
