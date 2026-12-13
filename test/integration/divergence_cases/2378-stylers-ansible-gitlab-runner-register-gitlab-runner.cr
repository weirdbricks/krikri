describe "divergence corpus" do
  it "replays 2378-stylers-ansible-gitlab-runner-register-gitlab-runner" do
    expected, actual, report = divergence_transcripts(2378, "stylers-ansible-gitlab-runner-register-gitlab-runner")
    assert_equal(expected, actual, report)
  end
end
