# dmf-mf-mxl-writer: producer-side image for the mxl-k8s demo pipeline.
#
# Builds mxl-gst-testsrc (and supporting binaries) from the libmxl source
# the go-mxl-builder/runtime pair at GO_MXL_TAG was built from, so the
# writer links the same libmxl ABI and writes the same flow header layout
# as the mxl-k8s gateway that reads its flows. The README has the bump
# policy and the patch series applied on top.

# renovate: datasource=docker depName=ghcr.io/qvest-digital/go-mxl-builder
ARG GO_MXL_TAG=1.1.0-rc.20

# MXL_SRC and MXL_REF are the repository and commit named in go-mxl's
# .github/libmxl.version at GO_MXL_TAG.
ARG MXL_SRC=https://github.com/qvest-digital/mxl.git
ARG MXL_REF=121615e37950e8ca2cc4a7b82e8e4a065a0cb323

# libmxl-monitoring counts what mxl-gst-testsrc's writer calls return (patch
# 0011) and judges mxl-writer-nmos's BCP-008 monitors (bcp008.h, from 0.6.0);
# built into the same tree and linked statically. Checked out by
# commit, which a moved tag cannot change; the tag names the release it is.
# renovate: datasource=github-tags depName=marquies/libmxl-monitoring
ARG MONITORING_TAG=v0.6.0
ARG MONITORING_REF=449f446ca2ce341e3a885bce6c204fe071870253

# NvNmos, NVIDIA's C API over nmos-cpp, provides the NMOS Node mxl-writer-nmos
# runs: IS-04 registration, the IS-05 Connection API and BCP-007-03's MXL
# transport. Its dependencies take the better part of an hour to compile, so it
# is not built here: dmf-mf-mxl-compositor publishes it as an image tagged by
# the NvNmos commit and the hash of the files that build it. Pinned by digest
# as well, so a re-pushed tag cannot change the library under the build.
# libnvnmos.so links its own dependencies statically and is built on the Debian
# release the go-mxl images are; it does not link libmxl. The image carries its
# own SBOM fragment: NvNmos with its patches and the conan packages it links.
ARG NVNMOS_IMAGE=ghcr.io/qvest-digital/dmf-mf-mxl-compositor/nvnmos:36fb7db9b5616a26f77164de735c15171e01aaed-82c53cd1@sha256:6c8237a99db73ea35ebd85e0af8e70dbc1e2ececde1114633aadd17f4810b54e

FROM ${NVNMOS_IMAGE} AS nvnmos

# Stage 1: build mxl-gst-testsrc against the canonical libmxl
FROM ghcr.io/qvest-digital/go-mxl-builder:${GO_MXL_TAG} AS build
ARG MXL_REF
ARG MXL_SRC
ARG MONITORING_REF

# opentelemetry-cpp with its OTLP/HTTP exporter, for libmxl-monitoring's OTLP
# exporter (patch 0012). go-mxl-builder does not carry it; installed from the
# image's vcpkg ports in classic mode, in a layer of its own that only a new
# GO_MXL_TAG rebuilds. What this image builds from source is recorded with
# sbom.sh in the RUN that builds it, as /opt/mxl-writer/share/sbom/; CI merges
# that into the image SBOM, which lists none of it otherwise. The same RUN
# collects its license texts under /opt/mxl-writer/share/licenses/<component>/,
# which the runtime image ships as /usr/share/licenses/: the binaries link it
# statically. vcpkg-* helper ports run only at build time and are left out.
COPY sbom.sh /tmp/sbom.sh
RUN /root/vcpkg/vcpkg install "opentelemetry-cpp[otlp-http]" --x-install-root=/opt/otel \
 && sh /tmp/sbom.sh vcpkg /opt/mxl-writer/share/sbom/opentelemetry-cpp.cdx.json /opt/otel \
 && for f in /opt/otel/x64-linux/share/*/copyright; do \
      port=$(basename "$(dirname "$f")"); \
      case $port in vcpkg-*) continue ;; esac; \
      mkdir -p "/opt/mxl-writer/share/licenses/$port"; \
      cp "$f" "/opt/mxl-writer/share/licenses/$port/"; \
    done

WORKDIR /src
COPY patches/ /patches/
# Full clone, then checkout the pinned ref. A shallow `git fetch --depth=1
# origin <SHA>` fails (exit 128) when the server doesn't allow fetching an
# arbitrary commit by SHA (uploadpack.allowReachableSHA1InWant off) -- which is
# the GitHub default. A full clone has the commit in history, so checkout works
# whether MXL_REF is a SHA, branch, or tag.
RUN git clone "${MXL_SRC}" . \
 && git checkout "${MXL_REF}" \
 && git apply /patches/*.patch \
 && sh /tmp/sbom.sh git /opt/mxl-writer/share/sbom/mxl-writer.cdx.json \
      mxl-tools . /patches/*.patch \
 && mkdir -p /opt/mxl-writer/share/licenses/mxl-tools \
 && cp -r LICENSE.txt LICENSES /opt/mxl-writer/share/licenses/mxl-tools/
RUN git clone https://github.com/marquies/libmxl-monitoring.git libmxl-monitoring \
 && git -C libmxl-monitoring checkout "${MONITORING_REF}" \
 && sh /tmp/sbom.sh git /opt/mxl-writer/share/sbom/mxl-writer.cdx.json \
      libmxl-monitoring libmxl-monitoring \
 && mkdir -p /opt/mxl-writer/share/licenses/libmxl-monitoring \
 && cp libmxl-monitoring/LICENSE /opt/mxl-writer/share/licenses/libmxl-monitoring/ \
 && echo 'add_subdirectory(libmxl-monitoring)' >> CMakeLists.txt

# go-mxl-builder ships vcpkg with stduuid + spdlog + fmt + libfabric
# already provisioned; reuse its toolchain rather than re-fetching. The ports
# the configure step installs into build/vcpkg_installed/ are compiled into
# the tools as well; go-mxl records them in the libmxl SBOM the base image
# carries, and their license texts are collected here.
RUN cmake -S . -B build \
        -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DMXL_ENABLE_FABRICS_OFI=ON \
        -DMXL_MONITORING_OTLP=ON \
        -DCMAKE_PREFIX_PATH=/opt/otel/x64-linux \
        -DCMAKE_TOOLCHAIN_FILE=/root/vcpkg/scripts/buildsystems/vcpkg.cmake \
    && for f in build/vcpkg_installed/x64-linux/share/*/copyright; do \
         port=$(basename "$(dirname "$f")"); \
         case $port in vcpkg-*) continue ;; esac; \
         mkdir -p "/opt/mxl-writer/share/licenses/$port"; \
         cp "$f" "/opt/mxl-writer/share/licenses/$port/"; \
       done \
    && cmake --build build --target mxl-gst-testsrc mxl-info -j

# The flow definition mxl-gst-testsrc hands to libmxl, which stores it as
# flow_def.json. The build runs the test and fails with it.
COPY tools/mxl-gst-flowdef-test/ /src/tools/mxl-gst-flowdef-test/
RUN echo 'add_subdirectory(mxl-gst-flowdef-test)' >> tools/CMakeLists.txt \
    && cmake -S . -B build \
    && cmake --build build --target mxl-gst-flowdef-test -j \
    && build/tools/mxl-gst-flowdef-test/mxl-gst-flowdef-test

# The faults mxl-gst-testsrc writes on command (patch 0013). The build runs the
# test and fails with it.
COPY tools/mxl-gst-faults-test/ /src/tools/mxl-gst-faults-test/
RUN echo 'add_subdirectory(mxl-gst-faults-test)' >> tools/CMakeLists.txt \
    && cmake -S . -B build \
    && cmake --build build --target mxl-gst-faults-test -j \
    && build/tools/mxl-gst-faults-test/mxl-gst-faults-test

# mxl-writer-status, which serves the ring state of the writer's flows, builds
# in the same tree against the same libmxl target. It comes after the other
# tools, so a change to it, or to the version it reports, leaves their layers
# cached; cmake then rebuilds only its own targets. The build runs its tests
# and fails with them.
COPY tools/mxl-writer-status/ /src/tools/mxl-writer-status/
RUN echo 'add_subdirectory(mxl-writer-status)' >> tools/CMakeLists.txt
# What the tool reports as its version: the release, or the commit.
ARG VERSION=dev
RUN cmake -S . -B build -DMXL_WRITER_STATUS_VERSION="${VERSION}" \
    && cmake --build build --target mxl-writer-status mxl-writer-status-tests -j \
    && build/tools/mxl-writer-status/mxl-writer-status-tests

# mxl-writer-nmos, the NMOS Node that runs mxl-gst-testsrc once per flow, in
# the same tree against NvNmos. The build runs its tests and fails with them.
COPY --from=nvnmos /opt/nvnmos /opt/nvnmos
COPY tools/mxl-writer-nmos/ /src/tools/mxl-writer-nmos/
COPY test/nmos/phase-probe.cpp /src/tools/mxl-writer-nmos/
RUN echo 'add_subdirectory(mxl-writer-nmos)' >> tools/CMakeLists.txt \
    && cmake -S . -B build -DNVNMOS_ROOT=/opt/nvnmos \
    && cmake --build build --target mxl-writer-nmos mxl-writer-nmos-tests mxl-phase-probe -j \
    && build/tools/mxl-writer-nmos/mxl-writer-nmos-tests

# Stage 2: runtime
FROM ghcr.io/qvest-digital/go-mxl-runtime:${GO_MXL_TAG}

# GStreamer plugin set the testsrc pipeline needs. Kept minimal -- no
# x11 / playbin chain here; the writer is headless and pushes v210 into
# libmxl, not a display sink.
RUN apt-get update && apt-get install -y --no-install-recommends \
        gstreamer1.0-plugins-base \
        gstreamer1.0-plugins-good \
        gstreamer1.0-plugins-bad \
        gstreamer1.0-x \
        libpango-1.0-0 \
        libpangocairo-1.0-0 \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /src/build/tools/mxl-gst/mxl-gst-testsrc /usr/bin/mxl-gst-testsrc
COPY --from=build /src/build/tools/mxl-info/mxl-info       /usr/bin/mxl-info
COPY --from=build /src/build/tools/mxl-writer-status/mxl-writer-status /usr/bin/mxl-writer-status
COPY --from=build /src/build/tools/mxl-writer-nmos/mxl-writer-nmos     /usr/bin/mxl-writer-nmos
COPY --from=nvnmos /opt/nvnmos/lib/libnvnmos.so /usr/local/lib/
RUN ldconfig
COPY --from=nvnmos /opt/nvnmos/share/sbom/ /opt/nvnmos/share/sbom/
COPY --from=nvnmos /opt/nvnmos/share/licenses/ /opt/nvnmos/share/licenses/
COPY --from=build /opt/mxl-writer/share/sbom/ /opt/mxl-writer/share/sbom/
COPY --from=build /opt/mxl-writer/share/licenses/ /usr/share/licenses/

# Flow definition template the producer script substitutes per-flow UUIDs
# into before handing the rendered JSON to mxl-gst-testsrc -v. Path
# matches the upstream jonasohland/mxl image so existing producer scripts
# keep working without modification.
RUN mkdir -p /home/mxl
COPY --from=build /src/lib/tests/data/v210_flow.json  /home/mxl/v210_flow.json
COPY --from=build /src/lib/tests/data/audio_flow.json /home/mxl/audio_flow.json

# Default to 720p (1284x720, chroma 642x720) instead of the upstream 1080p:
# ~44% the pixels -> the v210<->I420 overlay conversions (single-thread bound)
# run well under one core, with zero grain backfill. Width is 1284, not 1280:
# the v210 unpacker requires width divisible by 6 (1280 is not), and 1284 is
# a 16:9-ish width. 1296 (not 1284) is also divisible by 48, so the v210
# row stride has no padding (packed == padded) -- the GStreamer videoconvert in
# the compositor rejects the padded case, showing empty (green) tiles.
RUN sed -i 's/1920/1296/g; s/1080/720/g; s/960/648/g' /home/mxl/v210_flow.json

ENTRYPOINT ["/usr/bin/mxl-gst-testsrc"]
