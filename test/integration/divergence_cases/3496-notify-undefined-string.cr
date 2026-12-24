describe "divergence corpus" do
  it "replays 3496-notify-undefined-string" do
    expected, actual, report = divergence_transcripts(3496, "notify-undefined-string")
    assert_equal(expected, actual, report)
  end
end
