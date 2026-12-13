describe "divergence corpus" do
  it "replays 2163-claranet-apt-apt-conf-syntax-error" do
    expected, actual, report = divergence_transcripts(2163, "claranet-apt-apt-conf-syntax-error")
    assert_equal(expected, actual, report)
  end
end
