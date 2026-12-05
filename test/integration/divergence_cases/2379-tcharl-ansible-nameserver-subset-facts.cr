describe "divergence corpus" do
  it "replays 2379-tcharl-ansible-nameserver-subset-facts" do
    expected, actual, report = divergence_transcripts(2379, "tcharl-ansible-nameserver-subset-facts")
    assert_equal(expected, actual, report)
  end
end
