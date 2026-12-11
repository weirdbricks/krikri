describe "divergence corpus" do
  it "replays 2640-ufw-version-parse-failure" do
    expected, actual, report = divergence_transcripts(2640, "ufw-version-parse-failure")
    assert_equal(expected, actual, report)
  end
end
