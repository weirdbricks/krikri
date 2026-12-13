describe "divergence corpus" do
  it "replays 2151-arknoll-selenium-check-download" do
    expected, actual, report = divergence_transcripts(2151, "arknoll-selenium-check-download")
    assert_equal(expected, actual, report)
  end
end
