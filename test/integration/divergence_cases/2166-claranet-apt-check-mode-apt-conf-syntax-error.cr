describe "divergence corpus" do
  it "replays 2166-claranet-apt-check-mode-apt-conf-syntax-error" do
    expected, actual, report = divergence_transcripts(2166, "claranet-apt-check-mode-apt-conf-syntax-error")
    assert_equal(expected, actual, report)
  end
end
