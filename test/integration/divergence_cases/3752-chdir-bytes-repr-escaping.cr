describe "divergence corpus" do
  it "replays 3752-chdir-bytes-repr-escaping" do
    expected, actual, report = divergence_transcripts(3752, "chdir-bytes-repr-escaping")
    assert_equal(expected, actual, report)
  end
end
