describe "divergence corpus" do
  it "replays 2877-invalid-connection-settings" do
    expected, actual, report = divergence_transcripts(2877, "invalid-connection-settings")
    assert_equal(expected, actual, report)
  end
end
