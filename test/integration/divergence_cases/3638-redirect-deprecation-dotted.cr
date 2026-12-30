describe "divergence corpus" do
  it "replays 3638-redirect-deprecation-dotted" do
    expected, actual, report = divergence_transcripts(3638, "redirect-deprecation-dotted")
    assert_equal(expected, actual, report)
  end
end
