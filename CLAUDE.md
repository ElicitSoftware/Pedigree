# Elicit Pedigree — Claude Context

R/Pedixplorer pedigree-drawing service exposed over HTTP by `plumber`
(`plumber.R`). FHHS calls it to render pedigree images; the umbrella compose
stack publishes it on port `8083`. There is no Java, Quarkus, Vaadin, or
Maven in this module; the image is built with `buildDockerImage.sh`.

Every path except `GET /healthz` requires `Authorization: Bearer <token>`, where the token is
the platform's service token, read from `ELICIT_SERVICE_TOKEN` (at least 32 characters; a
shorter one stops the start). Without the variable `/svg` answers 503; a missing or wrong
token gets 401. The token and the presented header are never logged; keep it that way.
`ci/smoke.sh` supplies a test literal of its own (`SMOKE_TOKEN` overrides it) and checks all
of these answers.

## Tools

There is no `.run/` configuration for this module, and the Quarkus and Vaadin plugins do not
apply. `ci/smoke.sh` is the test.

## Git

- `main` changes only through a pull request whose CI check (image build plus a smoke test
  of `/healthz`, `/svg` and the service token) passed. Branch as `<type>/<issue>-<slug>`; never set
  the hook's `ELICIT_ALLOW_PROTECTED` override yourself.
- Never append a `Co-Authored-By: Claude` (or similar AI co-author) trailer to
  commit messages.

## Where the Rest Lives

`.claude/rules/` (loaded when matching files are touched): `image.md` (the unprivileged user, the
request and pedigree size limits, the version on `/healthz`) and `notice.md` (`Notice.txt` is
written by the build; never edit it).
