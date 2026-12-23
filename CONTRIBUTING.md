# Contributing to Rift

Bug reports, ideas and pull requests are welcome.

## Before you start
- For anything bigger than a small fix, open an issue first.
- Rift is source-available, not open source. You may fork it to contribute, but not to reuse or redistribute it. See [LICENSE](LICENSE).

## Pull requests
1. Fork the repository and create a branch.
2. Keep each pull request to one change.
3. Run the checks for what you touched:
   - Agent: `cd agent && npx tsc -p . --noEmit && RIFT_SKIP_ACCOUNT=1 npm test`
   - App: `cd app && flutter analyze`
4. Use [Conventional Commits](https://www.conventionalcommits.org), for example `fix(app): keep the scroll position`.
5. Add this sentence to the pull request description: **"I agree to the contribution terms in CONTRIBUTING.md."**

## Contribution terms
By submitting a contribution, you agree that:
- You wrote it, or have the right to submit it under these terms.
- You keep the copyright to your contribution.
- You give Mohammed Salah Amine Ghorab a perpetual, worldwide, non-exclusive, royalty-free, irrevocable license, including under any patents you hold that cover it, to use, modify, distribute, sublicense and sell your contribution as part of Rift, under any license.
- You provide it as is, without warranty, and are not owed payment for it.
