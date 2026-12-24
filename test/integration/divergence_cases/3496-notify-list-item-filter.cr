describe "divergence corpus" do
  it "replays 3496-notify-list-item-filter" do
    expected, actual, report = divergence_transcripts(3496, "notify-list-item-filter")
    assert_equal(expected, actual, report)
  end
end
