describe "divergence corpus" do
  it "replays 2530-apt-repository-review" do
    expected, actual, report = divergence_transcripts(2530, "apt-repository-review")
    assert_equal(expected, actual, report)
  end
end
