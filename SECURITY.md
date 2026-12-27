# Security policy

## Report a vulnerability

Do not open a public issue, a discussion or a pull request for a vulnerability.

Report it in private on GitHub:
[open a private report](https://github.com/mandax/you/security/advisories/new).
Only you and the maintainers can read it.

Write these items in the report:

- The version of You: the image tag or the commit.
- The configuration that is necessary, for example a feature flag or SCIM.
- The steps that show the problem, and what an attacker gets.

Remove real secrets, tokens and personal data from the report. Test only on an
instance that you own.

## Supported versions

Only the latest release gets security repairs. There are no repairs for older
releases.

| Version | Security repairs |
|---|---|
| The [latest release](https://github.com/mandax/you/releases/latest) | Yes |
| All older releases | No. Upgrade to the latest release |

## Security news for Operators

- Each repaired vulnerability gets a
  [security advisory](https://github.com/mandax/you/security/advisories) after
  its release is out. The advisory gives the affected versions.
- To get a message for each new release, select **Watch**, **Custom** and
  **Releases** on the page of the repository.
- Read the release notes before you upgrade. A release that needs a step from
  you has the text `BREAKING CHANGES`.
