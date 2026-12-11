describe "divergence corpus" do
  it "replays 2532-apt-key-review" do
    expected, actual, report = divergence_transcripts(2532, "apt-key-review")
    assert_equal(expected, actual, report)
  end
end
