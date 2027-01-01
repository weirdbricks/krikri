describe "divergence corpus" do
  it "replays 3921-test-failure-origin-block" do
    expected, actual, report = divergence_transcripts(3921, "test-failure-origin-block")
    assert_equal(expected, actual, report)
  end
end
