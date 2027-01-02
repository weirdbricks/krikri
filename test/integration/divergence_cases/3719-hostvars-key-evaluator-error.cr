describe "divergence corpus" do
  it "replays 3719-hostvars-key-evaluator-error" do
    expected, actual, report = divergence_transcripts(3719, "hostvars-key-evaluator-error")
    assert_equal(expected, actual, report)
  end
end
