describe "divergence corpus" do
  it "replays 2378-stylers-ansible-gitlab-runner-create-list-of-configured-runners" do
    expected, actual, report = divergence_transcripts(2378, "stylers-ansible-gitlab-runner-create-list-of-configured-runners")
    assert_equal(expected, actual, report)
  end
end
