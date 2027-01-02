describe "divergence corpus" do
  it "replays 3955-template-header-bytes-literal" do
    expected, actual, report = divergence_transcripts(3955, "template-header-bytes-literal")
    assert_equal(expected, actual, report)
  end
end
