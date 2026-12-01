# frederick_api_gem

## Mutation testing

The GitHub Actions workflow `mutation-change.yml` runs Evilution (our private
fork, `BookerSoftwareInc/ms-evilution`, pinned in `Gemfile.mutation`) against
the specs on every PR that changes Ruby under `lib/`, mutating only the
methods the PR touched. A surviving mutant is a change to the code no test
noticed; the job summary lists them. The check is REPORT-ONLY for now: it
lists survivors without failing the PR. Once this repo's existing gaps are
backfilled, a surviving mutant will fail the PR. Either way, fix a survivor
with a test. A mutant no honest test can catch (equivalent, log text, a tool
limit) goes in `.evilution-suppressions.yml` with a reason; never suppress a
missing test. Installing Evilution needs read access to
`BookerSoftwareInc/ms-evilution` (in CI, the `BUNDLE_GITHUB__COM` secret). To
run it locally, use `BUNDLE_GEMFILE=Gemfile.mutation` (the gem has no
Gemfile.lock, so bundler resolves `Gemfile.mutation.lock`, which is
gitignored) and
`bundle exec evilution run --changed-since origin/master --example-targeting suite --jobs 2`.
Evilution takes a list of files, not a directory: for the whole gem, pass
`$(find lib -name '*.rb' | sort)`. The gem needs no database or Redis; the
suite runs in seconds, so the coverage map is built in the run.

**Before adding a suppression**, check each of these. An independent review of
campaignzee's first 606 suppressions found 142 that honest tests catch and 14
wrong reasons; most came from skipping one of these checks:

- An "equivalent" claim is proven, not argued: apply the mutant by hand, run
  the specs that use the code (the whole suite here, it is cheap), and put the
  result in the reason ("applied by hand: 0 of 155 examples fail").
- Output something reads is behaviour, so it gets a test: the URL, method,
  headers, query and body of each request the client sends (WebMock), the
  records it returns, and the error a caller sees.
- A client that is not ActiveRecord does not behave like it: `.first` and
  `.last` on a json_api_client query make different requests.
- "Order does not matter" is false when the loop can raise part way through.
- Try empty, blank and array input before calling a branch unreachable.
- "Needs a code change" names the change, so the code owners can act on it.
- Whoever writes a suppression does not approve it: the PR check's summary
  lists every suppression a PR adds for a reviewer who did not write it.
