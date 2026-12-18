describe "divergence corpus" do
  it "replays 3042-wide-template-int-literal" do
    expected, actual, report = divergence_transcripts(3042, "wide-template-int-literal")
    assert_equal(expected, actual, report)
  end
end
