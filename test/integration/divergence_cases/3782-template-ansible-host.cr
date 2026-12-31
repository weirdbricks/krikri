describe "divergence corpus" do
  it "replays 3782-template-ansible-host" do
    expected, actual, report = divergence_transcripts(3782, "template-ansible-host")
    assert_equal(expected, actual, report)
  end
end
