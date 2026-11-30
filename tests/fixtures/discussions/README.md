# Discussions fixtures

Made-up data for the `discussions` and `publicguard` tests; owners are `octo`
and `acme`, and `octo/private` is the fixture private repository. No real
name belongs here.

- `list.tsv`: what `discussions list` prints, six rows in its nine columns
  (state, kind, waits, ref, updated, origin, title, url, gist). Five refs are
  in `octo/private` (an open idea, an open plan waiting on `needs-human`, a
  parked idea, a resolved plan, a dropped idea); the sixth is an open,
  published idea in `octo/demo` whose gist shares four words with the first.
- `categories.json`: the answer `gh api graphql` gives for the categories
  query (slug and name), GitHub's six default categories plus `plans`.
- `discussion.json`: the answer for one Discussion (a body opening
  `Concerns: octo/demo`, no labels, two comments: one by `octo`, one by
  `stranger`).

The stand-ins are `tests/helpers/discussions-stub` and
`tests/helpers/publicguard-stub`.
