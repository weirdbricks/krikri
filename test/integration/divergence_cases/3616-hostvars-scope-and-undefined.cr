describe "divergence corpus" do
  it "replays 3616-hostvars-scope-and-undefined" do
    expected, actual, report = divergence_transcripts(3616, "hostvars-scope-and-undefined")
    assert_equal(expected, actual, report)
  end
end
