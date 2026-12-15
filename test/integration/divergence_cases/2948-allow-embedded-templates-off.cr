describe "divergence corpus" do
  it "replays 2948-allow-embedded-templates-off" do
    expected, actual, report = divergence_transcripts(2948, "allow-embedded-templates-off")
    assert_equal(expected, actual, report)
  end
end
