describe "divergence corpus 3936 looped unreachable register aggregate" do
  it "replays 3936-looped-unreachable-register-aggregate" do
    expected, actual, report = divergence_transcripts(3936, "looped-unreachable-register-aggregate")
    assert_equal(expected, actual, report)
  end
end
