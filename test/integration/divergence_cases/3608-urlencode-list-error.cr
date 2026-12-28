describe "divergence corpus" do
  it "replays 3608-urlencode-list-error" do
    expected, actual, report = divergence_transcripts(3608, "urlencode-list-error")
    assert_equal(expected, actual, report)
  end
end
