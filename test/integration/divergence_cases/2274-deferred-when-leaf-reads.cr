describe "divergence corpus" do
  it "replays 2274-deferred-when-leaf-reads" do
    expected, actual, report = divergence_transcripts(2274, "deferred-when-leaf-reads")
    assert_equal(expected, actual, report)
  end
end
