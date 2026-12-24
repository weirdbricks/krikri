describe "divergence corpus" do
  it "replays 3294-own-role-vars-win" do
    expected, actual, report = divergence_transcripts(3294, "own-role-vars-win")
    assert_equal(expected, actual, report)
  end
end
