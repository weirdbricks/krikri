describe "divergence corpus" do
  it "replays 2614-package-nameless-apt-shape" do
    expected, actual, report = divergence_transcripts(2614, "package-nameless-apt-shape")
    assert_equal(expected, actual, report)
  end
end
