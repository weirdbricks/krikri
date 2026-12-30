describe "divergence corpus" do
  it "replays 3702-read-paths-fqcn-object-only-test" do
    expected, actual, report = divergence_transcripts(3702, "read-paths-fqcn-object-only-test")
    assert_equal(expected, actual, report)
  end
end
