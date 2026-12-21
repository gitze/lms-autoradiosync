# Lyrion PRs: what michaelherger wants

From his 664 PR comments in 2026 (LMS-Community/slimserver), checked 2026-12-20.

## The big one: AI-made PRs

He reviews alone and has little time. AI PRs are "cheap to do, but expensive to validate".

- He may refuse AI PRs unless the author can explain it **in their own words**, **answers simple questions**, and doesn't flood the PR with comments (#1750 and the thread around it).
- Long, detailed AI replies that miss his point frustrate him. Answer his question first, in one or two sentences (#1750).
- "Please give your assistant a break." Too many findings in a row are too much to review (#1756).
- A series of refactoring PRs "out of nowhere" looked like AI for its own sake to him (#1503).

## The PR

- **One problem per PR.** No PRs built on other PRs, unless each is big enough on its own (#1756).
- **Small and on topic.** He asks why unrelated lines changed (#1536). "Changes for the sake of change" are noise in the history.
- **Say what it fixes and where you tested it**, including platforms (#1560).
- **Steps to reproduce**, ideally without your own scripts (#1738, and in issues).
- **Tests for big changes in critical places** (#1765, #1749 have a `t/*.t`).
- **Say the risk**: what triggers the new code, and can it affect normal setups like plain radio stations (#1743).
- **Base**: fixes go to `public/9.2`. 9.1 is "bug fixes only". He asks for a 9.1 rebase himself when he wants one (#1517).
- **Sign off every commit** (`git commit -s`). The DCO bot fails a PR whose commits lack a `Signed-off-by:` line, and it can't be merged that way. We missed this on #1780 and #1781 and fixed it with `git commit --amend -s --no-edit` and a force-push.

## The code

- **Tabs**, not spaces (#1709).
- **No whitespace changes** to lines you don't otherwise touch (#1709).
- **Short comments.** "10:1 comment:code … I know AI agents like them" (#1667). One line of why is enough.
- **Don't document the past.** "If the code is gone, it's gone." (#1756)
- **Cover similar cases, not just one.** Why add one special case when there are others like it (several reviews)?
- **Think about other platforms** (Windows, path encoding) (#1685, #1768).
- **Keep the history clean.** Rebase or squash noisy commits (#1514).

## After opening

- Don't rush. He would rather revert than "open up a new can of worms".
- He sometimes fixes it his own way and closes the PR (#1764). That is a good outcome.
- Answers like "Thanks!" are his normal OK. A short "Thanks for the review" is enough back.

## For us

- One PR per bug cause. Leave time between PRs.
- PR text: problem, fix, test. A few lines each, no essay. Written or reworded by the user.
- Commits with `git commit -s`. Check the PR's checks (`gh pr checks`) right after opening.
- Diff without debug lines and without comment blocks. One `t/` test if it fits.
- Be ready to answer his questions yourself, briefly.
- No AI mention in PRs, commits or replies (user's decision, 2026-12-20).
