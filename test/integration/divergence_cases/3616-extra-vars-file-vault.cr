describe "divergence corpus" do
  it "replays 3616-extra-vars-file-vault" do
    expected, actual, report = divergence_transcripts(3616, "extra-vars-file-vault")
    assert_equal(expected, actual, report)
  end
end
