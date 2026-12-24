describe "divergence corpus" do
  it "replays 3458-become-user-keyword-chain" do
    expected, actual, report = divergence_transcripts(3458, "become-user-keyword-chain")
    assert_equal(expected, actual, report)
  end
end
