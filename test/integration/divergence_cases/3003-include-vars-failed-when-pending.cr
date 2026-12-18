describe "divergence corpus" do
  it "replays 3003-include-vars-failed-when-pending" do
    expected, actual, report = divergence_transcripts(3003, "include-vars-failed-when-pending")
    assert_equal(expected, actual, report)
  end
end
