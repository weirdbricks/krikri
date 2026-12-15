describe "divergence corpus" do
  it "replays 2856-yaml-unsigned-exponent-string" do
    expected, actual, report = divergence_transcripts(2856, "yaml-unsigned-exponent-string")
    assert_equal(expected, actual, report)
  end
end
