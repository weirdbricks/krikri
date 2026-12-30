describe "divergence corpus" do
  it "replays 3733-template-environment-os-environ-leak" do
    expected, actual, report = divergence_transcripts(3733, "template-environment-os-environ-leak")
    assert_equal(expected, actual, report)
  end
end
