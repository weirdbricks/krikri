describe "divergence corpus" do
  it "replays 2621-firewalld-info-zone-gather" do
    expected, actual, report = divergence_transcripts(2621, "firewalld-info-zone-gather")
    assert_equal(expected, actual, report)
  end
end
