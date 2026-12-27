---
paths:
  - "Notice.txt"
  - "notices.R"
  - "Dockerfile"
---

# Notice.txt is generated

`Notice.txt` lists every R package in the image with its version and declared license. Never
edit it: `notices.R` writes it from the image's own library during the build, the repository's
copy must equal the image's (`ci/smoke.sh` fails otherwise), and a change to the Dockerfile's
pins is followed by `docker run --rm --entrypoint cat <image> /app/Notice.txt > Notice.txt`.
