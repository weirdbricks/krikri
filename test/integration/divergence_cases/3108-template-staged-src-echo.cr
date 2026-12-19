describe "divergence corpus" do
  it "replays 3108-template-staged-src-echo" do
    expected, actual, report = divergence_transcripts(3108, "template-staged-src-echo")
    assert_equal(expected, actual, report)
  end
end
