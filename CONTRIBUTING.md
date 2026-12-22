# Working on MacLounge

Start with [the setup guide](docs/team-setup.md). The synthetic demo runs without a phone, a provider account or personal files. The [shared vision](AGENTS.md), [team milestones](docs/TEAM_GOAL.md) and [implementation plan](docs/superpowers/plans/2026-12-22-maclounge-team-release.md) explain which behavior each issue covers.

## Reproduce a problem

Use a new output directory. Write down the commit, tools, command, expected result and what happened. For a connection problem, use the [device report](.github/ISSUE_TEMPLATE/device.yml). Distinguish a simulator, a mock peer and two physical devices.

Keep raw logs, recordings, addresses, registration codes, account details and real documents private. Use synthetic examples and check the entire diff for secrets and local paths.

## Prepare a change

1. Start from the current `main` in an isolated checkout. Reproduce the issue with a failing test. Run that test again after the change and record the number selected, failures and skips.
2. Follow [local CI](docs/local-ci.md) for the relevant suites. State the exact commit, environment and results. Describe untested steps and how to roll back. Keep the test data separate from your own installation.
3. For the team plan, keep each issue and its tests in one commit. Group the three commits in one milestone PR and link the corresponding issues and prerequisite revision. Leave review and merge to the maintainer. A change to the reviewed commit requires another check.

The [MacLounge license](LICENSE) covers this repository's own code. Check the terms for third-party material separately. The team preview remains under development. External contribution intake for the joint work and distribution of builds are on hold.
