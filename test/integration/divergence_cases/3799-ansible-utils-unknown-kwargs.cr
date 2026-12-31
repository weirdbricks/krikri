describe "divergence corpus" do
  it "replays 3799-ansible-utils-unknown-kwargs" do
    expected, actual, report = divergence_transcripts(3799, "ansible-utils-unknown-kwargs")
    assert_equal(expected, actual, report)
  end
end
