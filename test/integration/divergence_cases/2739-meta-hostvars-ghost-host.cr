describe "divergence corpus" do
  it "replays 2739-meta-hostvars-ghost-host" do
    expected, actual, report = divergence_transcripts(2739, "meta-hostvars-ghost-host")
    assert_equal(expected, actual, report)
  end
end
