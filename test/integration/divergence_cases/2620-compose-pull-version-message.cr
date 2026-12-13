describe "divergence corpus" do
  it "replays 2620-compose-pull-version-message" do
    expected, actual, report = divergence_transcripts(2620, "compose-pull-version-message")
    assert_equal(expected, actual, report)
  end
end
