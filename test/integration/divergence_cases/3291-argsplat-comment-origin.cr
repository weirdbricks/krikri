describe "divergence corpus" do
  it "replays 3291-argsplat-comment-origin" do
    expected, actual, report = divergence_transcripts(3291, "argsplat-comment-origin")
    assert_equal(expected, actual, report)
  end
end
