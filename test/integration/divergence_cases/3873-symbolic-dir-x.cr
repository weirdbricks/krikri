describe "divergence corpus" do
  it "replays 3873-symbolic-dir-x" do
    expected, actual, report = divergence_transcripts(3873, "symbolic-dir-x")
    assert_equal(expected, actual, report)
  end
end
