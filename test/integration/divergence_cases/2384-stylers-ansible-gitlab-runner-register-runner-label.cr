describe "divergence corpus" do
  it "replays 2384-stylers-ansible-gitlab-runner-register-runner-label" do
    expected, actual, report = divergence_transcripts(2384, "stylers-ansible-gitlab-runner-register-runner-label")
    assert_equal(expected, actual, report)
  end
end
