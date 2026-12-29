describe "divergence corpus" do
  it "replays 3618-wire-float-text" do
    expected, actual, report = divergence_transcripts(3618, "wire-float-text")
    assert_equal(expected, actual, report)
  end
end
