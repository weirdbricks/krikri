describe "divergence corpus" do
  it "replays 3006-yum-repository-list-param-verbatim" do
    expected, actual, report = divergence_transcripts(3006, "yum-repository-list-param-verbatim")
    assert_equal(expected, actual, report)
  end
end
