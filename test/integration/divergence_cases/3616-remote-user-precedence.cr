describe "divergence corpus" do
  it "replays 3616-remote-user-precedence" do
    expected, actual, report = divergence_transcripts(3616, "remote-user-precedence")
    assert_equal(expected, actual, report)
  end
end
