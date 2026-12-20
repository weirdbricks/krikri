describe "divergence corpus" do
  it "replays 3099-andrelohmann-gitlab-apt-add-gitlab-ee-repo" do
    expected, actual, report = divergence_transcripts(3099, "andrelohmann-gitlab-apt-add-gitlab-ee-repo")
    assert_equal(expected, actual, report)
  end
end
