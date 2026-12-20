describe "divergence corpus" do
  it "replays 3119-yum-argspec-backend-naming" do
    expected, actual, report = divergence_transcripts(3119, "yum-argspec-backend-naming")
    assert_equal(expected, actual, report)
  end
end
