describe "divergence corpus" do
  it "replays 3496-notify-template-list-undefined" do
    expected, actual, report = divergence_transcripts(3496, "notify-template-list-undefined")
    assert_equal(expected, actual, report)
  end
end
