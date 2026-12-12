describe "divergence corpus" do
  it "replays 2610-package-facts-apt-cache" do
    expected, actual, report = divergence_transcripts(2610, "package-facts-apt-cache")
    assert_equal(expected, actual, report)
  end
end
