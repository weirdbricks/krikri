describe "divergence corpus" do
  it "replays 2587-import-role-public-allowdup" do
    expected, actual, report = divergence_transcripts(2587, "import-role-public-allowdup")
    assert_equal(expected, actual, report)
  end
end
