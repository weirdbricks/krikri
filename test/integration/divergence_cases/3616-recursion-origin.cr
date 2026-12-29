describe "divergence corpus" do
  it "replays 3616-recursion-origin" do
    expected, actual, report = divergence_transcripts(3616, "recursion-origin")
    assert_equal(expected, actual, report)
  end
end
