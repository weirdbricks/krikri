describe "divergence corpus" do
  it "replays 2867-path-join-arity" do
    expected, actual, report = divergence_transcripts(2867, "path-join-arity")
    assert_equal(expected, actual, report)
  end
end
