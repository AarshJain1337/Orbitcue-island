# Security

Please [report vulnerabilities privately on GitHub](https://github.com/AarshJain1337/Orbitcue-island/security/advisories/new). Include the OrbitCue version or commit, macOS version, affected integration, and steps to reproduce the behavior with a disposable project.

Keep the following out of public issues and pull requests.

- API keys, authentication headers, cookies, and private keys
- Session IDs, transcript files, approval payloads, and shell history
- Agent configuration, hook backups, and OrbitCue’s Application Support folder
- Local clips, project commands, deployment tokens, filenames, Git patches, and build logs
- Screenshots containing account details, real prompts, or private paths

Use **Try a preview** for public screenshots. If a real credential has been exposed, revoke or rotate it with its provider before sharing a redacted report.

Read [Local data](docs/GUIDE.md#local-data) for what OrbitCue reads and stores.

Use only project scripts and folders you trust. OrbitCue runs saved commands under your login account. Verify a listener’s owner before stopping it. Review error excerpts before sending them to an agent. Redaction is best effort. Keep service tokens in the Keychain-backed fields in project settings. Restrict each one to the minimum read access needed for that project.
