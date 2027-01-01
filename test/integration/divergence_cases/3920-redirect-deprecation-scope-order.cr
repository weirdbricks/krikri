describe "divergence corpus" do
  it "replays 3920-redirect-deprecation-scope-order" do
    expected, actual, report = divergence_transcripts(3920, "redirect-deprecation-scope-order")
    assert_equal(expected, actual, report)
  end
end
