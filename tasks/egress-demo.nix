{
  account = "default";
  egressAllow = [ "example.com" ];
  memMib = 2048;
  name = "egress-demo";
  steps = [
    "curl -sS -m 20 https://example.com/ -o /oikos-out/page.html; echo allow_rc=$?; wc -c /oikos-out/page.html"
    "curl -sS -m 20 https://example.org/ -o /oikos-out/denied.html; echo deny_rc=$?"
  ];
  timeoutSeconds = 180;
  vcpu = 2;
  workspace = ./example-workspace;
}
