describe "divergence corpus" do
  it "replays 2078-l3d-restic-test-the-binary" do
    expected, actual, report = divergence_transcripts(2078, "l3d-restic-test-the-binary")
    assert_equal(expected, actual, report)
  end
end
