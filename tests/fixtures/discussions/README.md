# Discussions fixtures

Made-up data for the `discussions` and `publicguard` tests; owners are `octo`
and `acme`, and `octo/private` is the fixture private repository. No real
name belongs here.

- `list.tsv`: what `discussions list` prints, six rows in its nine columns
  (state, kind, waits, ref, updated, origin, title, url, gist). Five refs are
  in `octo/private` (an open idea, an open plan waiting on `needs-human`, a
  parked idea, a resolved plan, a dropped idea); the sixth is an open,
  published idea in `octo/demo` whose gist shares four words with the first.
- `categories.json`: the answer `gh api graphql` gives for the repository
  query `discussions` makes (the repository id, whether Discussions are on, each
  category's id, slug and name, and its labels, none here): GitHub's six default
  categories plus `plans`.
- `discussion.json`: the answer for one Discussion, with the viewing account
  (`octo`) beside it: node ids, a body opening `Concerns: octo/demo`, no labels,
  two comments, one by `octo` and one by `stranger`.

- `plan/`: one plan and what posting it must leave on a Discussion, for
  `tests/discussions-plan.bats`. `plan.md` is canonical (758 characters, three
  `Step` headings, a code fence holding a run of two empty lines). Posted with
  `DISCUSSIONS_PART_MAX=400` to `octo/private#d7`, as the first plan comment
  that discussion holds, it leaves four comments: `summary.md` (the Sign-off
  rows, the index and the data line; its part links are the stand-in's counted
  `https://example.invalid/c/<k>`) and `part-1.md` to `part-3.md`. Each file is
  a comment's body and one newline. They were written by hand from the format,
  not pasted from the program's output.

The stand-ins are `tests/helpers/discussions-stub` and
`tests/helpers/publicguard-stub`.
