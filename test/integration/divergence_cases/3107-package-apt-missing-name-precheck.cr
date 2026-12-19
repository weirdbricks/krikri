describe "divergence corpus" do
  it "replays 3107-package-apt-missing-name-precheck" do
    expected, actual, report = divergence_transcripts(3107, "package-apt-missing-name-precheck")
    assert_equal(expected, actual, report)
  end
end
