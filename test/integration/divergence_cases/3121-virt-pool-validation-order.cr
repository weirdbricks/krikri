describe "divergence corpus" do
  it "replays 3121-virt-pool-validation-order" do
    expected, actual, report = divergence_transcripts(3121, "virt-pool-validation-order")
    assert_equal(expected, actual, report)
  end
end
