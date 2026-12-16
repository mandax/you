# Standards sources for the Standards axis

Select by the paths in the diff. A repo file is the primary source. It
overrides the smell baseline.

## Always

- `AGENTS.md` at the repo root, and `CLAUDE.md` when there is one.
- `CONTEXT.md`: the domain language. A new name that uses a word in an
  `_Avoid_` line is a `judgement` finding. Admin and Operator are different
  people; a mix-up in code, docs or copy is a `hard` finding.
- Git rules: work on a branch and open a PR against `main` (no direct push
  to `main`). A PR title is a Conventional Commit with the issue numbers at
  the end, because release-please reads it (`docs/ops/release.md`). A commit
  title is one plain imperative sentence, and its prefix is optional. No co-author
  trailer. PR body with the `pr` skill.
- Project rules:
  - SQLite only. A change that adds a Postgres or MySQL path, adapter or
    query is a `hard` finding.
  - An env var lives in all of its homes: `.env.example`, the
    `services.you.environment` allowlist in `docker-compose.yml`, the table
    in `docs/ops/deploy.md`, and the table in `docs/ops/docker.md`. A value that a login depends on is
    environment-only: it goes in `Settings.forbidden_keys/0` and the boot
    validates it. Each missing home is a `hard` finding.
  - A change that needs Operator action has a `!` in the PR title and a
    `BREAKING CHANGE:` text in the PR body (`docs/ops/release.md`).
    release-please writes `CHANGELOG.md`; a PR does not edit it.
  - A security default is the safe one (deny, distrust, off). A default that
    trusts client input is a `hard` finding.
  - Idiomatic is a MUST. Each choice uses the standard way of its ecosystem
    (Elixir, Phoenix, Ecto, Req, Bandit). A deviation is a `hard` finding
    unless the PR names it and gives a hard reason.
  - Tests stay few and fast: one test for each behaviour, no test that
    repeats a path, no test of a library or of an implementation detail.
    A test that uses the database never sets `async: true`: SQLite has one
    writer (#161), and `You.DataCase` refuses it. `mix test.partitions` gives
    the parallel work, with one database for each partition. `async: true`
    is the default for a test with no database, unless it changes global
    state (`Application.put_env/3`, a named process). Do not change the
    `async` flag of a test whose `@moduledoc` gives its reason.
    A test that cannot fail on the bug that it names (for example
    two identical requests that assert two outcomes) is a `hard` finding.
  - A test stub server binds port 0 through `You.StubServer.start!/1`. A
    fixed port is a `hard` finding.
  - Keep it simple (KIS): the least code that reaches the goal. Flag
    speculative mechanisms, layers and options as `judgement` findings. KIS
    never overrides the rules above, the code quality standards or
    composability; when they conflict, they win.

## By path

```
path in the diff              sources
lib/**/*.ex, *.exs, test/**   AGENTS.md "Elixir guidelines", "Test
                              guidelines", "Ecto Guidelines"; no nested
                              `case`; @doc/@moduledoc, no inline narration
priv/repo/migrations          reversible: `change` that Ecto can reverse,
                              or `up` + `down`; `execute(up, down)`, never
                              a one-argument `execute/1` in `change`; no
                              empty `down`; `Ecto.Enum` on a string column
lib/you_web/**                no business logic in the web layer: a context
                              in lib/you/ owns it; AGENTS.md "Phoenix v1.8
                              guidelines", "Authentication", "Phoenix HTML
                              guidelines"
lib/you_web/live/console*     AGENTS.md tabs rule (`tab_strip/1`, tab as a
                              path segment) and pagination rule (query
                              string, `pager/1`)
lib/you_web/router.ex         each route in the right pipeline; each login
                              or reset endpoint keeps its rate limit
docs/**                       written for the Operator (deploy, upgrade) or
                              the Admin (users, apps), as CONTEXT.md says
assets/**                     light and dark theme both work
```

Skip a rule that a linter or gate already enforces (`mix format`,
`compile --warnings-as-errors`, `deps.unlock --unused`).

## Smell baseline (Fowler, Refactoring ch. 3)

Each smell is a `judgement` finding, never `hard`. A repo rule overrides it.

- Mysterious Name: a name does not show what the thing does or holds. Fix:
  rename it.
- Duplicated Code: the same logic shape in more than one hunk or file. Fix:
  extract the shared shape.
- Feature Envy: a function uses the data of another object more than its own.
  Fix: move it to that data.
- Data Clumps: the same fields or parameters travel together. Fix: make one
  type.
- Primitive Obsession: a primitive or string stands for a domain concept.
  Fix: give the concept its own small type.
- Repeated Switches: the same switch on the same type in more than one place.
  Fix: one map or polymorphism.
- Shotgun Surgery: one change needs edits in many files. Fix: gather the
  parts into one module.
- Divergent Change: one module changes for unrelated reasons. Fix: split it.
- Speculative Generality: an abstraction or parameter that the spec does not
  need. Fix: delete it.
- Message Chains: a long `a.b().c().d()` walk. Fix: hide the walk behind one
  function.
- Middle Man: a module that only delegates. Fix: call the real target.
- Refused Bequest: an implementer that ignores most of what it inherits. Fix:
  use composition.
