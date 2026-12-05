describe "divergence corpus" do
  it "replays 2365-darkwizard242-keybase-apt-source-list-unreadable" do
    expected, actual, report = divergence_transcripts(2365, "darkwizard242-keybase-apt-source-list-unreadable")
    assert_equal(expected, actual, report)
  end
end
