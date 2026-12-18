describe "divergence corpus" do
  it "replays 3029-loop-item-interpreter-discovery-stamp" do
    expected, actual, report = divergence_transcripts(3029, "loop-item-interpreter-discovery-stamp")
    assert_equal(expected, actual, report)
  end
end
