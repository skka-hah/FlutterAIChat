# Security Policy

## Supported Versions

Security fixes are applied to the `main` branch and included in subsequent releases.

| Branch / Release | Supported |
| --- | --- |
| `main` (latest) | Yes |
| Latest tagged `vX.Y.Z` release | Yes |
| Older snapshots / preview builds | No |

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues or pull requests.

Instead, report vulnerabilities privately through [GitHub Security Advisories](https://github.com/skka-hah/FlutterAIChat/security/advisories/new).

When submitting a report, please include:

- Affected platform (`Android Standard`, `Android Labs`, `iOS`, `macOS`, or `Web`) and commit SHA or release version.
- Steps to reproduce or a minimal proof of concept.
- Expected impact (for example, credential leakage, sandbox traversal, WebView privilege escalation, or unauthorized tool execution).

You can expect an initial acknowledgment within **3 business days** and periodic status updates until a fix is released.

## Security Boundaries & In-Scope Areas

We especially welcome reports involving:

- **Credential & secret handling**: API keys, local defaults (`config/local_defaults.json`), or signing material leaking into release artifacts, logs, exports, or diagnostics.
- **File sandbox & workspace isolation**: Agent file tools escaping `/workspaces`, `/memories`, or `/skills`, symlink traversal, or unauthorized permanent deletion.
- **Tool & mini-application runtime**: Bypassing explicit user confirmation/approval, unauthorized device capability access (camera, photos, share), or WebView isolation escapes.
- **Product boundary isolation**: Labs-only host capabilities, dependencies, or permissions entering Standard builds.
- **External integrations**: Untrusted Skill packages, MCP servers, or webpage content causing unintended host actions.
