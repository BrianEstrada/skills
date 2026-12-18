# Skills

My personal collection of agent skills, installable with the [skills](https://skills.sh) CLI into Claude Code, Cursor, Codex, and other agents.

## Skills

| Category | Skill | What it does |
|---|---|---|
| `code-review` | [`adversarial-review-feedback`](skills/code-review/adversarial-review-feedback/SKILL.md) | Checks each claim in a PR review against the code, fixes only what holds up, logs the outcomes in the PR description, then commits and pushes. |
| `code-review` | [`diffcop-loop`](skills/code-review/diffcop-loop/SKILL.md) | Checks [Diffcop](https://github.com/BrianEstrada/diffcop) feedback on a GitHub PR, verifies findings, pushes tested fixes and waits for CI to report **All good**. |
| `kotlin` | [`kotlin-backend-testing`](skills/kotlin/kotlin-backend-testing/SKILL.md) | Writing and fixing Kotlin backend tests: Kotest, MockK, Strikt, `@MicronautTest` and Testcontainers. |

## Install

```bash
# Pick skills interactively
npx skills add BrianEstrada/skills

# See what's available
npx skills add BrianEstrada/skills --list

# Install one skill globally for Claude Code
npx skills add BrianEstrada/skills --skill <name> -g -a claude-code

# Install everything, no prompts
npx skills add BrianEstrada/skills --skill '*' -g -y
```

Keep installed skills current with `npx skills update`, and remove one with `npx skills remove <name>`.

## Layout

```
skills/
  <category>/               # e.g. kotlin, code-review
    <skill-name>/
      SKILL.md              # required: frontmatter with `name` + `description`
      references/           # optional: longer docs the skill links to
      scripts/              # optional: helper scripts
template/SKILL.md.tmpl  # starting point for new skills (not a SKILL.md, so it isn't installable)
```

Categories are only folders for organising this repo. The CLI installs by skill name, so names must be unique across all categories.

## Adding a skill

1. `mkdir -p skills/<category>/<skill-name> && cp template/SKILL.md.tmpl skills/<category>/<skill-name>/SKILL.md`
2. Set `name` (lowercase, hyphens; must match the folder) and `description` in the frontmatter.
3. Write the instructions, then check it's picked up: `npx skills add . --list`
4. Add a row to the table above.
5. Commit and push. It's installable immediately.
