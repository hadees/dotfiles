# Plan: a made-up thing

A plan for the discussions tests. Nothing here is real.

## Sign-off

1. Yes, build it.
2. Strike this row to stop.

## Build sequence

| Step | Files | Needs |
| --- | --- | --- |
| 1 | a.txt | none |
| 2 | b.txt | 1 |
| 3 | c.txt | 2 |

## Step 1: the first thing

Write a.txt with these lines, the two empty ones kept:

```
alpha


omega
```

Verify: run the check on a.txt and read its output.

## Step 2: the second thing

Write b.txt after a.txt exists. It holds the word beta and
nothing else, because the third step reads it back.

Verify: run the check on b.txt.

## Step 3: the third thing

Write c.txt from b.txt. Going wrong: c.txt written before
b.txt, which the needs column rules out.

Verify: run the check on c.txt.
