# 4-Track (Quatre Pistes)

## HARD RULE: THIS REPOSITORY IS PUBLIC. NOTHING THAT IDENTIFIES THE OWNER GOES IN IT. NO EXCEPTIONS.

Before every commit and every push, run `node tools/privacy-check.mjs`. If it fails, do not commit or push. Fix it first.
GitHub runs the same check on every push (.github/workflows/privacy.yml).

Never put any of these in a file, a commit message, a branch name, an issue or a pull request:
- the owner's name, username, email address, phone number, address, school, employer or city
- any account ID, project ID, API key, token, password or secret (keys go in the hosting dashboard, never in git)
- links to the owner's sites, deployed app address, chat sessions, Notion, Google or any private page
- recordings, photos, screenshots or documents (they carry voices, faces, places and metadata)
- anything copied from the owner's other repositories

Commits are signed `Claude <noreply@anthropic.com>`: set GIT_AUTHOR_* and GIT_COMMITTER_* to that for every commit.
Commit messages carry no session links (no `Claude-Session:` line) in this repository.
If something personal is ever pushed, stop, tell the owner, and remove it from the history before doing anything else.

## What is here
- Web app (index.html, app.js, sw.js): deployed by Cloudflare from `main`. Files it must not publish are listed in `.assetsignore`.
- iPhone app (ios/): Swift + AVAudioEngine. GitHub builds an unsigned .ipa (.github/workflows/ios.yml);
  the owner installs it with Sideloadly and their own Apple ID. Nothing about their Apple ID goes in this repo.
