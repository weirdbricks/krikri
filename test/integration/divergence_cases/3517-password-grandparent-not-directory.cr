describe "divergence corpus" do
  it "replays 3517-password-grandparent-not-directory" do
    expected, actual, report = divergence_transcripts(3517, "password-grandparent-not-directory")
    assert_equal(expected, actual, report)
  end
end
