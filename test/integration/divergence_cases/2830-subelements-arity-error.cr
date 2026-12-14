describe "divergence corpus" do
  it "replays 2830-subelements-arity-error" do
    expected, actual, report = divergence_transcripts(2830, "subelements-arity-error")
    assert_equal(expected, actual, report)
  end
end
