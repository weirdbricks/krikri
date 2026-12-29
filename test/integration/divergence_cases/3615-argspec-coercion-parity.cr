describe "divergence corpus" do
  it "replays 3615-argspec-coercion-parity" do
    expected, actual, report = divergence_transcripts(3615, "argspec-coercion-parity")
    assert_equal(expected, actual, report)
  end
end
