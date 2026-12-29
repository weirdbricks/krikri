describe "divergence corpus" do
  it "replays 3629-action-internal-keys" do
    expected, actual, report = divergence_transcripts(3629, "action-internal-keys")
    assert_equal(expected, actual, report)
  end
end
