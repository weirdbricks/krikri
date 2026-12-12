describe "divergence corpus" do
  it "replays 2660-ansible-delegated-vars-magic-set" do
    expected, actual, report = divergence_transcripts(2660, "ansible-delegated-vars-magic-set")
    assert_equal(expected, actual, report)
  end
end
