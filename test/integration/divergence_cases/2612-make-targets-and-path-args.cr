describe "divergence corpus" do
  it "replays 2612-make-targets-and-path-args" do
    expected, actual, report = divergence_transcripts(2612, "make-targets-and-path-args")
    assert_equal(expected, actual, report)
  end
end
