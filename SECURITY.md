# Security policy

## Reporting a vulnerability

Please report suspected security vulnerabilities privately using
[GitHub Private Vulnerability Reporting](https://github.com/chr1st0ph3rGG/hering/security/advisories/new).
Do not publish vulnerability details, exploit code, credentials or sensitive
report data in public issues, discussions or pull requests.

If the private reporting form is unavailable, open a public issue asking for
a private contact method without disclosing any vulnerability details.

Useful information for a private report:

- affected Hering version or commit and Elixir/OTP versions;
- affected component and potential security impact;
- minimal reproduction or relevant logs, with credentials and unrelated
  confidential data removed;
- any known mitigation.

The maintainers will assess reports and coordinate disclosure through the
private advisory. Please allow time for investigation and remediation before
public disclosure.

## Supported versions

Hering is experimental. Please report issues affecting the latest published
preview or the current default branch. Fixes are evaluated for the current
development version; backports and response deadlines are not guaranteed.

## Scope

Security issues include unintended execution, exposure of secrets or private
source/report data, and violations of the documented worker or report
publication boundaries. Ordinary coverage inaccuracies, documented unsupported
constructs and feature requests belong in the public issue tracker unless
there is a security impact.
