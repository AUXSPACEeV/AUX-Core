# Toolchain image for export.sh: kicad-cli + zip + rsync + ImageMagick 7 + git.
#
# The repository is not baked in; it is bind-mounted at /repo at run time, so
# the image only has to be rebuilt when the KiCad version changes. Use
# export-docker.sh, which builds the image and runs it with the right mounts.
#
# The -full variant ships the KiCad 3D model library (${KICAD10_3DMODEL_DIR}),
# which the STEP export and the renders need.
# Bump together with the KiCad version the project is saved with (and the
# KiBot image in .github/workflows/kibot.yml).
ARG KICAD_IMAGE=kicad/kicad:10.0.9-full
FROM ${KICAD_IMAGE}

USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends imagemagick rsync zip git tzdata \
 && rm -rf /var/lib/apt/lists/* \
 && command -v magick \
 # The repo is mounted from the host and may be owned by another uid.
 && git config --system --add safe.directory '*'

# export.sh only needs a writable HOME for kicad-cli's config; the container
# may run as an arbitrary uid (docker run --user), so don't rely on /home/kicad.
ENV HOME=/tmp/home
RUN mkdir -m 1777 /tmp/home

USER kicad
WORKDIR /repo
ENTRYPOINT ["/repo/export.sh"]
CMD ["--help"]
