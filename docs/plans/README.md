# Plans

This directory holds the plans the operator signed, one file each, named for the
plan.

- A file is a copy of the planner's report. Lead commits it at the go, in a pull
  request of its own, and nobody edits it by hand.
- When the planner revises the report, Lead commits the revision over the file
  the same way.
- After the go, `plan-ready` and every worker read this file, not the report.
- A plan that names private things is not here: it is committed whole to the
  owner's private repository.
- The issues a plan became are named in its parent issue; `discussions go`
  makes them from this file.
