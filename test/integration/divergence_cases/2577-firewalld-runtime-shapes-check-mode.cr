describe "divergence corpus" do
  it "replays 2577-firewalld-runtime-shapes-check-mode" do
    expected, actual, report = divergence_transcripts(2577, "firewalld-runtime-shapes-check-mode")
    assert_equal(expected, actual, report)
  end
end
