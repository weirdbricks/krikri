describe "divergence corpus" do
  it "replays 3631-template-content-required-args" do
    expected, actual, report = divergence_transcripts(3631, "template-content-required-args")
    assert_equal(expected, actual, report)
  end
end
