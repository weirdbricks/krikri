describe "divergence corpus" do
  it "replays 2633-meta-free-form-args" do
    expected, actual, report = divergence_transcripts(2633, "meta-free-form-args")
    assert_equal(expected, actual, report)
  end
end
