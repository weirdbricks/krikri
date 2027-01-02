describe "divergence corpus" do
  it "replays 4018-to-json-profile-dotted-module" do
    expected, actual, report = divergence_transcripts(4018, "to-json-profile-dotted-module")
    assert_equal(expected, actual, report)
  end
end
