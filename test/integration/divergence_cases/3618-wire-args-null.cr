describe "divergence corpus" do
  it "replays 3618-wire-args-null" do
    expected, actual, report = divergence_transcripts(3618, "wire-args-null")
    assert_equal(expected, actual, report)
  end
end
