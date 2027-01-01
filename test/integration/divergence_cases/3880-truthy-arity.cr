describe "divergence corpus" do
  it "replays 3880-truthy-arity" do
    expected, actual, report = divergence_transcripts(3880, "truthy-arity")
    assert_equal(expected, actual, report)
  end
end
