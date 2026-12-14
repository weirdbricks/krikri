describe "divergence corpus" do
  it "replays 2780-import-playbook-collection-fqcn" do
    expected, actual, report = divergence_transcripts(2780, "import-playbook-collection-fqcn")
    assert_equal(expected, actual, report)
  end
end
