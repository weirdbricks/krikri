describe "divergence corpus" do
  it "replays 2354-azavea-terraform-checksums-content-loop-source" do
    expected, actual, report = divergence_transcripts(2354, "azavea-terraform-checksums-content-loop-source")
    assert_equal(expected, actual, report)
  end
end
