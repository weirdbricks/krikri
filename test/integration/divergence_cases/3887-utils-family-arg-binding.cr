describe "divergence corpus" do
  it "replays 3887-utils-family-arg-binding" do
    expected, actual, report = divergence_transcripts(3887, "utils-family-arg-binding")
    assert_equal(expected, actual, report)
  end
end
