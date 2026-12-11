describe "divergence corpus" do
  it "replays 2635-virt-net-unsupported-parameter" do
    expected, actual, report = divergence_transcripts(2635, "virt-net-unsupported-parameter")
    assert_equal(expected, actual, report)
  end
end
