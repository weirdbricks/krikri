describe "divergence corpus" do
  it "replays 3187-make-invalid-locale-leak" do
    expected, actual, report = divergence_transcripts(3187, "make-invalid-locale-leak")
    assert_equal(expected, actual, report)
  end
end
