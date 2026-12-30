describe "divergence corpus" do
  it "replays 3740-template-output-encoding-encode" do
    expected, actual, report = divergence_transcripts(3740, "template-output-encoding-encode")
    assert_equal(expected, actual, report)
  end
end
