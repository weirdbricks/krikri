describe "divergence corpus" do
  it "replays 2721-enable-plugins" do
    expected, actual, report = divergence_transcripts(2721, "enable-plugins")
    assert_equal(expected, actual, report)
  end
end
