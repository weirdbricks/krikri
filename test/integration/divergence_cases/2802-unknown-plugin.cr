describe "divergence corpus" do
  it "replays 2802-unknown-plugin" do
    expected, actual, report = divergence_transcripts(2802, "unknown-plugin")
    assert_equal(expected, actual, report)
  end
end
