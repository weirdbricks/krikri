describe "divergence corpus" do
  it "replays 2338-package-apt-glob-already-installed" do
    expected, actual, report = divergence_transcripts(2338, "package-apt-glob-already-installed")
    assert_equal(expected, actual, report)
  end
end
