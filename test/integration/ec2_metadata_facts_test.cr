require "../minitest_helper"

# ec2_metadata_facts only makes sense on a real EC2 instance - this dev/CI
# box isn't one, so only the "can't reach IMDS" failure path is
# exercisable here; the spec makes the service unreachable by construction
# (a dead local proxy) rather than by the network's state, see below. The
# full tree-walk/fact-flattening logic needs live verification on a real
# EC2 host - see KNOWN_MISSING.md.

describe "ec2_metadata_facts plugin" do
  it "fails cleanly when the metadata service is unreachable" do
    # The spec pins the clean-failure shape by routing the child's requests
    # at a dead local proxy (127.0.0.1:9 - refused on loopback), which the
    # plugin honors exactly as urlopen honors http_proxy/NO_PROXY: the
    # request fails at the PROXY connection with the wording Python
    # reports for it. Routing there instead of relying on the network's
    # state matters because this dev box's network now reaches a live
    # IMDS responder at 169.254.169.254 (probed 2026-12-31: the token PUT
    # answers 200 with a real token), so "off EC2, nothing listens" no
    # longer holds by itself - the dead proxy keeps the spec identical on
    # every host. KRIKRI_EC2_METADATA_TIMEOUT_SECONDS=1 keeps a hung proxy
    # attempt from waiting out the production connect window. The env
    # rides the CHILD only (PluginSpecHelper.run's env: parameter) - never
    # this process's own ENV under -p N.
    result = PluginSpecHelper.run("ec2_metadata_facts", {} of String => String,
      env: {
        "KRIKRI_EC2_METADATA_TIMEOUT_SECONDS" => "1",
        "http_proxy"                          => "http://127.0.0.1:9",
        "HTTP_PROXY"                          => "http://127.0.0.1:9",
        "no_proxy"                            => "krikri-spec-no-bypass.invalid",
        "NO_PROXY"                            => "krikri-spec-no-bypass.invalid",
      })

    result["failed"].as_bool.must_equal(true)
    # Real's fetch_url folds whatever escaped urllib into info['msg'] and
    # fails "Failed to retrieve metadata token from AWS: {msg}" with the
    # info dict under `response` (issue #3118): "Request failed: <urlopen
    # error ...>" where the token PUT never connects, "HTTP Error N: ..."
    # on a cloud runner whose IMDS answers with an error - the
    # distinction is the environment's, not the plugin's.
    msg = result["msg"].as_s
    msg.must_match(/Failed to retrieve metadata (?:token )?from AWS: (?:Request failed: <urlopen error [^>]+>|HTTP Error \d+)/)
    # the whole fetch_url info dict rides along as `response`
    result["response"]?.nil?.must_equal(false)
    result["response"]["msg"].as_s.must_equal(msg.split(": ", 2)[1])
    result["response"]["url"].as_s.must_include("169.254.169.254")
  end

  it "fails cleanly for an out-of-range metadata_token_ttl_seconds" do
    result = PluginSpecHelper.run("ec2_metadata_facts", {"metadata_token_ttl_seconds" => "0"})

    result["failed"].as_bool.must_equal(true)
    result["msg"].as_s.must_include("metadata_token_ttl_seconds")
  end
end
