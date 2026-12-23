describe "divergence corpus" do
  it "replays 3271-looped-include-included-before-load-error" do
    expected, actual, report = divergence_transcripts(3271, "looped-include-included-before-load-error")
    assert_equal(expected, actual, report)
  end
end
