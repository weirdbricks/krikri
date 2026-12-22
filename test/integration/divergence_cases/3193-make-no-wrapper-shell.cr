describe "divergence corpus" do
  it "replays 3193-make-no-wrapper-shell" do
    expected, actual, report = divergence_transcripts(3193, "make-no-wrapper-shell")
    assert_equal(expected, actual, report)
  end
end
