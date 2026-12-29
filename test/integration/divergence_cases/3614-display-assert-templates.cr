describe "divergence corpus" do
  it "replays 3614-display-assert-templates" do
    expected, actual, report = divergence_transcripts(3614, "display-assert-templates")
    assert_equal(expected, actual, report)
  end
end
