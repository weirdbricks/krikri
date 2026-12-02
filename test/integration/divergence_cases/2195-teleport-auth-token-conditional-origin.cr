describe "divergence corpus" do
  it "replays 2195-teleport-auth-token-conditional-origin" do
    expected, actual, report = divergence_transcripts(2195, "teleport-auth-token-conditional-origin")
    assert_equal(expected, actual, report)
  end
end
