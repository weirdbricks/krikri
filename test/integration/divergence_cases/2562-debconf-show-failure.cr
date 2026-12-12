describe "divergence corpus" do
  it "replays 2562-debconf-show-failure" do
    expected, actual, report = divergence_transcripts(2562, "debconf-show-failure")
    assert_equal(expected, actual, report)
  end
end
