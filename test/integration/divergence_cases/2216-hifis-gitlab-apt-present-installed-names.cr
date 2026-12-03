describe "divergence corpus" do
  it "replays 2216-hifis-gitlab-apt-present-installed-names" do
    expected, actual, report = divergence_transcripts(2216, "hifis-gitlab-apt-present-installed-names")
    assert_equal(expected, actual, report)
  end
end
