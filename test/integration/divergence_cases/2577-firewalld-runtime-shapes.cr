describe "divergence corpus" do
  it "replays 2577-firewalld-runtime-shapes" do
    expected, actual, report = divergence_transcripts(2577, "firewalld-runtime-shapes")
    assert_equal(expected, actual, report)
  end
end
