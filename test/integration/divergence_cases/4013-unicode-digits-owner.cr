describe "divergence corpus" do
  it "replays 4013-unicode-digits-owner" do
    expected, actual, report = divergence_transcripts(4013, "unicode-digits-owner")
    assert_equal(expected, actual, report)
  end
end
