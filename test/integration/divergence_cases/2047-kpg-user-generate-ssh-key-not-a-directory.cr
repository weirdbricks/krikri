describe "divergence corpus" do
  it "replays 2047-kpg-user-generate-ssh-key-not-a-directory" do
    expected, actual, report = divergence_transcripts(2047, "kpg-user-generate-ssh-key-not-a-directory")
    assert_equal(expected, actual, report)
  end
end
