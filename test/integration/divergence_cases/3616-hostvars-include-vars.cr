describe "divergence corpus" do
  it "replays 3616-hostvars-include-vars" do
    expected, actual, report = divergence_transcripts(3616, "hostvars-include-vars")
    assert_equal(expected, actual, report)
  end
end
