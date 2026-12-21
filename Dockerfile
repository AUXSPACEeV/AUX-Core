# Toolchain image for export.sh: kicad-cli + zip + rsync + ImageMagick 7 +
# python3 + git.
#
# The repository is not baked in; it is bind-mounted at /repo at run time, so
# the image only has to be rebuilt when the KiCad version changes. Use
# export-docker.sh, which picks the KiCad version from the board file, builds
# the image and runs it with the right mounts.
#
# Use a -full image: it ships the KiCad 3D model library
# (${KICAD<n>_3DMODEL_DIR}), which the STEP export and the renders need.
ARG KICAD_IMAGE=kicad/kicad:10.0-full
FROM ${KICAD_IMAGE}

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends imagemagick rsync zip git python3 tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && command -v magick \
 # The repo is mounted from the host and may be owned by another uid.
 && git config --system --add safe.directory '*'

# kicad-cli only needs a writable HOME for its config; the container may run
# as an arbitrary uid (docker run --user), so don't rely on /home/kicad.
ENV HOME=/tmp/home
RUN mkdir -m 1777 /tmp/home

USER kicad
WORKDIR /repo
ENTRYPOINT ["/repo/export.sh"]
CMD ["--help"]
