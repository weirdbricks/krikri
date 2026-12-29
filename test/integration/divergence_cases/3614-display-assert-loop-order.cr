describe "divergence corpus" do
  it "replays 3614-display-assert-loop-order" do
    expected, actual, report = divergence_transcripts(3614, "display-assert-loop-order")
    assert_equal(expected, actual, report)
  end
end
