describe "divergence corpus" do
  it "replays 2217-lean-delivery-jenkins-slave-role-module-utils-shadow" do
    expected, actual, report = divergence_transcripts(2217, "lean-delivery-jenkins-slave-role-module-utils-shadow")
    assert_equal(expected, actual, report)
  end
end
