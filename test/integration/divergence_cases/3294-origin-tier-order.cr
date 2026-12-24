describe "divergence corpus" do
  it "replays 3294-origin-tier-order" do
    expected, actual, report = divergence_transcripts(3294, "origin-tier-order")
    assert_equal(expected, actual, report)
  end
end
