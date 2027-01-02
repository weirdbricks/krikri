describe "divergence corpus" do
  it "replays 3962-copy-validate-setgid-group" do
    expected, actual, report = divergence_transcripts(3962, "copy-validate-setgid-group")
    assert_equal(expected, actual, report)
  end
end
