---
name: pr
description: "Use when writing a PR body. Default for every pull request: run it whenever you open or rewrite a PR."
metadata:
  credits:
    skill: show-me
    author: Dex Horthy
    organisation: Humanlayer
    url: "https://github.com/humanlayer/skills/blob/main/plugins/show-me/skills/show-me/SKILL.md"
---

## Title and first line

- Title: a Conventional Commit, one plain sentence in the imperative, with the
  issue numbers at the end:
  `fix: trust X-Forwarded-For only as far as TRUSTED_PROXY_HOPS says (#141)`.
  release-please makes the version and the changelog from it
  (`docs/ops/release.md`). `feat` and `fix` give a release.
- First line of the body: `Closes #<n>.` for each issue that the PR closes.
  Then one sentence that gives the reason for the PR.
- No "Generated with" line and no co-author line.
- A change that needs Operator action (a new env var, a migration with a
  maintenance window, a changed default) has a `!` in its title and a
  `BREAKING CHANGE:` text for the Operator in the body. Use the block in
  `docs/ops/release.md`. Do not edit `CHANGELOG.md` by hand.
- Do not put secrets, tokens, private hostnames, IP addresses or personal
  data in the body, the screenshots or the test output that you paste.

## Body

Use this template for writing the PR body:

```markdown
## Summary

<diagram, diff-sketch, or tree>

## Evidence

- **Before:** <screenshot/output/failing test run>
  **After:** <screenshot/output/passing test run>

## Merge Danger

**Door:** <one-way or two-way>

<optional: description>

**Blast Radius:** <one-word description>

<optional: potential ramifications of merge>

## Decisions to review

<optional: decision --> reason, one line each>

## Not in this PR

<optional: what a reviewer looks for and does not find, and why>
```

## Sections

Do not write a preamble. Keep the prose short. Use the words of the code, the
issue and `CONTEXT.md`.

Keep it simple (KIS): use the fewest sections and visuals that show the
point. KIS never removes accuracy, the evidence or the merge danger.

### Summary

Select the smallest view that shows the important point.

- Show logic or an algorithm as pseudocode:

```text
on(save)
  if content is unchanged
    return cached result
  write new content
  return fresh result
```

- Show runtime control flow as a call tree:

```text
submitForm
  createSession
    persistPrompt
    launchAgent
  navigateToSession
```

- Show UI structure as a component tree, including state and module boundaries that matter:

```text
<SessionPage> (apps/example/src/routes/session.tsx)
  useSessionEvents()
  <SessionToolbar>
    <RunSkillButton> (packages/ui)
```

- Show file responsibility or a broad refactor as a shallow file tree:

```text
src/
├── commands/       # parses user actions
├── sessions/       # owns session state
└── transport/      # sends API requests
```

- Show component interaction, control flow, or data flow with Mermaid:

```mermaid
sequenceDiagram
    participant User
    participant UI
    participant Daemon
    User->>UI: choose command
    UI->>Daemon: send expanded prompt
    Daemon-->>UI: stream result
```

- Use `diff` when the point is what changes and the surrounding shape already exists. Match the diff shape to the topic.

For a component change:

```diff
 <SessionPage>
   useSessionEvents()
   <SessionToolbar>
+    <RunSkillButton />
   <SessionTimeline>
+    <SkillResultCard />
```

For a file-layout change:

```diff
 src/
 ├── commands/
+│   └── show-me.ts       # expands the slash command
 ├── sessions/
-└── transport.ts
+└── transport/
+    ├── client.ts
+    └── stream.ts
```

For a call-tree or call-stack change:

```diff
 submitForm
   createSession
     persistPrompt
+    expandSkillMention
     launchAgent
-  navigateToSession
+  navigateToSession
+    subscribeToEvents
```

For a state or control-flow change:

```diff
 on(save)
-  write content
+  if content is unchanged
+    return cached result
+  write new content
+  invalidate cache
```

- Show the whole block when most of it is new, when omitted context would hide ownership or order, or when the user needs a copyable target shape:

```ts
function expandSkill(command: string): string {
  const skillName = command.slice(1);
  return `use the ${skillName} skill`;
}
```

#### Guidance

Put each visual next to the short text that it supports. Keep only the
calls, files, props, states and boundaries that the reviewer needs.

Use one visual or a small number of them. Do not use all of them.

### Evidence

Show that the change works. Give a before and an after.

For a visual change, a screenshot is the best evidence.

For other changes, give test results or console output. Name the test that
failed before the change and passes after it.

### Merge Danger

Say if the PR is a one-way door or a two-way door. You can revert a two-way
door. You cannot revert a one-way door: a destructive migration, a deleted
column, a changed token format or a removed env var. A PR that is easy to
revert has less risk.

The blast radius is the area that the PR can break. Examples: the login
flow, the apps that use the API, the Operator's deploy, the console layout.

### Decisions to review

Optional. Put each decision on the left and its reason on the right, in a
code block. List each open question of the plan that you closed with its
recommendation.

### Not in this PR

Optional. Name what a reviewer looks for and does not find, and give the
reason.
