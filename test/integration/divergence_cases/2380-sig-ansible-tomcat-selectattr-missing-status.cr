describe "divergence corpus" do
  it "replays 2380-sig-ansible-tomcat-selectattr-missing-status" do
    expected, actual, report = divergence_transcripts(2380, "sig-ansible-tomcat-selectattr-missing-status")
    assert_equal(expected, actual, report)
  end
end
