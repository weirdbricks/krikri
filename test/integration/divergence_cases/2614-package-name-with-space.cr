describe "divergence corpus" do
  it "replays 2614-package-name-with-space" do
    expected, actual, report = divergence_transcripts(2614, "package-name-with-space")
    assert_equal(expected, actual, report)
  end
end
